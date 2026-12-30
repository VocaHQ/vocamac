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

    func testALeftoverThatIsNotAnsweringIsNotCalledStopped() async throws {
        let gateway = try start(GatewayEmbedController(defaults: defaults), script: "exec sleep 60")
        let nextRun = GatewayEmbedController(session: StubGateway.session { _ in nil }, defaults: defaults)

        await nextRun.refreshStatus()
        XCTAssertEqual(nextRun.status, .error(GatewayEmbedController.leftoverSilentMessage))
        XCTAssertEqual(nextRun.lastErrorMessage, GatewayEmbedController.leftoverSilentMessage)

        gateway.send(SIGKILL)
        let deadline = Date().addingTimeInterval(2)
        while gateway.isRunning, Date() < deadline { usleep(10_000) }
        await nextRun.refreshStatus()
        XCTAssertEqual(nextRun.status, .stopped)
        XCTAssertNil(nextRun.lastErrorMessage)
    }

    func testALeftoverThatExitsDuringARefreshIsStopped() async throws {
        let gateway = try start(GatewayEmbedController(defaults: defaults), script: "exec sleep 60")
        // It answers the first probe, then exits.
        let session = StubGateway.session { path in
            guard path == "/health/ready" else { return 200 }
            gateway.send(SIGKILL)
            let deadline = Date().addingTimeInterval(2)
            while gateway.isRunning, Date() < deadline { usleep(10_000) }
            return nil
        }
        let nextRun = GatewayEmbedController(session: session, defaults: defaults)
        XCTAssertNotNil(nextRun.leftover)

        await nextRun.refreshStatus()

        XCTAssertFalse(nextRun.isLive)
        XCTAssertEqual(nextRun.status, .stopped)
    }

    /// The first probe answered before Stop, the second after it: the old
    /// answer must not mark the stopped gateway as live again.
    func testARefreshOverlappingStopDoesNotBringTheGatewayBack() async throws {
        let secondProbe = expectation(description: "second probe")
        let stopped = DispatchSemaphore(value: 0)
        let session = StubGateway.session { path in
            guard path == "/health/ready" else { return 200 }
            secondProbe.fulfill()
            _ = stopped.wait(timeout: .now() + 5)
            return 200
        }
        let controller = GatewayEmbedController(session: session, defaults: defaults)
        _ = try start(controller, script: "exec sleep 60")

        let refresh = Task { await controller.refreshStatus() }
        await fulfillment(of: [secondProbe], timeout: 5)
        await controller.stop()
        stopped.signal()
        await refresh.value

        XCTAssertFalse(controller.isLive)
        XCTAssertEqual(controller.status, .stopped)
    }

    func testAGatewayStartedElsewhereSaysSo() {
        let detail = CalmAdvancedSummary.gatewayStatusDetail(
            status: .ready, isLive: true, isReady: true, startedByVocaMac: false
        )
        XCTAssertTrue(detail.contains("started outside VocaMac"))
    }

    // MARK: - Helpers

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

/// Answers the controller's probes without a server: a status code for a
/// path, or nil for a connection that fails.
private final class StubGateway: URLProtocol, @unchecked Sendable {
    // Set before the session is used, then only read.
    nonisolated(unsafe) private static var answer: @Sendable (String) -> Int? = { _ in nil }

    static func session(_ answer: @escaping @Sendable (String) -> Int?) -> URLSession {
        self.answer = answer
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubGateway.self]
        return URLSession(configuration: configuration)
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let code = Self.answer(url.path),
              let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
