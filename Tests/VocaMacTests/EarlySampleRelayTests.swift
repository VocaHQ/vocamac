// EarlySampleRelayTests.swift
// VocaMac

import os
import XCTest
@testable import VocaMac

final class EarlySampleRelayTests: XCTestCase {

    private final class Received: Sendable {
        private let chunks = OSAllocatedUnfairLock(initialState: [(offset: Int, samples: [Float])]())
        var sink: EarlySampleRelay.Sink { { samples, offset in self.chunks.withLock { $0.append((offset, samples)) } } }
        var offsets: [Int] { chunks.withLock { $0.map(\.offset) } }
        var samples: [Float] { chunks.withLock { $0.flatMap(\.samples) } }
    }

    func testReplaysWhatItHeldThenForwards() {
        let relay = EarlySampleRelay()
        let received = Received()
        relay.receive([1, 2], at: 0)
        relay.receive([3], at: 2)
        XCTAssertTrue(relay.canReplay)

        relay.connect(received.sink)
        relay.receive([4, 5], at: 3)

        XCTAssertEqual(received.offsets, [0, 3], "The held audio comes as one chunk")
        XCTAssertEqual(received.samples, [1, 2, 3, 4, 5])
        XCTAssertFalse(relay.canReplay, "It is handed over only once")
    }

    func testConnectingBeforeAnyAudioForwardsFromTheStart() {
        let relay = EarlySampleRelay()
        let received = Received()
        relay.connect(received.sink)
        relay.receive([1], at: 0)
        XCTAssertEqual(received.offsets, [0])
    }

    func testAGapOrTooMuchAudioCannotBeReplayed() {
        let gap = EarlySampleRelay()
        gap.receive([1], at: 0)
        gap.receive([2], at: 5)
        XCTAssertFalse(gap.canReplay)

        let long = EarlySampleRelay()
        long.receive([Float](repeating: 0, count: EarlySampleRelay.maxHeldSamples), at: 0)
        XCTAssertTrue(long.canReplay)
        long.receive([1], at: EarlySampleRelay.maxHeldSamples)
        XCTAssertFalse(long.canReplay)

        let received = Received()
        long.connect(received.sink)
        XCTAssertTrue(received.offsets.isEmpty)
    }

    func testLettingGoForwardsNothing() {
        let relay = EarlySampleRelay()
        relay.receive([1], at: 0)
        relay.connect(nil)
        relay.receive([2], at: 1)
        XCTAssertFalse(relay.canReplay)
    }

    /// Buffers keep coming on the audio thread while the session connects.
    func testNoBufferIsLostOrOvertakenWhileConnecting() async {
        for _ in 0..<50 {
            let relay = EarlySampleRelay()
            let received = Received()
            let feeding = Task.detached {
                for index in 0..<200 { relay.receive([Float(index)], at: index) }
            }
            relay.connect(received.sink)
            await feeding.value
            XCTAssertEqual(received.samples, (0..<200).map(Float.init))
        }
    }
}

@MainActor
final class ColdStartLiveSessionTests: XCTestCase {

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    /// Hold the key while the model loads; `released` lets go before it is ready.
    private func dictateThroughAModelLoad(released: Bool) async -> (AppState, TestMocks) {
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
        mocks.audioEngine.stopRecordingResult = [Float](repeating: 0.2, count: 16_000)

        let start = Task { await appState.startRecording() }
        let reachedGate = await gate.waitUntilReached()
        XCTAssertTrue(reachedGate)
        await waitUntil { mocks.audioEngine.isCurrentlyRecording && mocks.audioEngine.onAudioSamples != nil }
        mocks.audioEngine.onAudioSamples?([Float](repeating: 0.2, count: 16_000), 0)
        if released { await appState.stopRecordingAndTranscribe() }
        gate.open()
        await start.value
        return (appState, mocks)
    }

    func testADictationStartedDuringAModelLoadGetsALiveSession() async {
        let (appState, mocks) = await dictateThroughAModelLoad(released: false)
        XCTAssertTrue(appState.isRecording)
        XCTAssertEqual(mocks.transcriber.streamingStartCount, 1)
        XCTAssertNotNil(mocks.audioEngine.onAudioSamples, "The relay stays on the microphone")
        await appState.cancelRecording()
    }

    func testADictationReleasedDuringTheLoadIsDecodedWhole() async {
        let (_, mocks) = await dictateThroughAModelLoad(released: true)
        XCTAssertEqual(mocks.transcriber.streamingStartCount, 0)
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData?.count, 16_000)
    }
}
