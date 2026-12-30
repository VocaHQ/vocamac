import AppKit
import XCTest
@testable import VocaMac

/// Quitting VocaMac left the gateway it had started running, and the next
/// run couldn't stop it.
@MainActor
final class GatewayLifecycleTests: XCTestCase {
    private let suiteName = "GatewayLifecycleTests-\(UUID().uuidString)"
    private var defaults: UserDefaults!
    private var directory: URL!
    private var started: [SpawnedProcessRecord] = []

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        started.forEach { $0.send(SIGKILL) }
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    func testQuittingStopsTheGateway() throws {
        let controller = GatewayEmbedController(defaults: defaults)
        let gateway = try start(controller, script: "exec sleep 60")

        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)

        XCTAssertFalse(gateway.isRunning)
        XCTAssertNil(savedRecord)
    }

    func testQuittingEndsAGatewayThatIgnoresPoliteSignals() throws {
        let controller = GatewayEmbedController(defaults: defaults)
        let gateway = try start(controller, script: "trap '' TERM INT; touch \"$0.ready\"; while :; do sleep 0.1; done")
        waitForFile("gateway.ready")

        controller.stopForTermination(secondsPerSignal: 0.3)

        XCTAssertFalse(gateway.isRunning)
    }

    func testTheNextRunCanStopALeftoverGateway() async throws {
        let crashed = GatewayEmbedController(defaults: defaults)
        let gateway = try start(crashed, script: "exec sleep 60")

        let nextRun = GatewayEmbedController(defaults: defaults)
        XCTAssertEqual(nextRun.leftover, gateway)
        XCTAssertTrue(nextRun.hasManagedProcess)

        await nextRun.stop()

        XCTAssertFalse(gateway.isRunning)
        XCTAssertFalse(nextRun.hasManagedProcess)
        XCTAssertEqual(nextRun.status, .stopped)
        XCTAssertNil(savedRecord)
    }

    /// A process number is reused after a restart; the program that has it
    /// now is not the gateway and must not be touched.
    func testAReusedProcessNumberIsLeftAlone() throws {
        let other = try start(GatewayEmbedController(defaults: defaults), script: "exec sleep 60")
        let json = #"{"pid":\#(other.pid),"startSeconds":1,"startMicroseconds":0}"#
        defaults.set(Data(json.utf8), forKey: GatewayPaths.spawnedProcessDefaultsKey)

        let controller = GatewayEmbedController(defaults: defaults)
        XCTAssertNil(controller.leftover)
        controller.stopForTermination(secondsPerSignal: 0.1)
        savedRecord?.send(SIGKILL)

        XCTAssertTrue(other.isRunning)
    }

    func testAGatewayStartedElsewhereSaysSo() {
        let detail = CalmAdvancedSummary.gatewayStatusDetail(
            status: .ready, isLive: true, isReady: true, startedByVocaMac: false
        )
        XCTAssertTrue(detail.contains("started outside VocaMac"))
    }

    // MARK: Helpers

    private var savedRecord: SpawnedProcessRecord? {
        SpawnedProcessRecord.load(from: defaults, key: GatewayPaths.spawnedProcessDefaultsKey)
    }

    private func start(_ controller: GatewayEmbedController, script: String) throws -> SpawnedProcessRecord {
        let url = directory.appendingPathComponent("gateway")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        try controller.spawnNativeProcess(executable: url.path)
        let record = try XCTUnwrap(savedRecord)
        started.append(record)
        XCTAssertTrue(record.isRunning)
        return record
    }

    private func waitForFile(_ name: String) {
        let path = directory.appendingPathComponent(name).path
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: path), Date() < deadline { usleep(10_000) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }
}
