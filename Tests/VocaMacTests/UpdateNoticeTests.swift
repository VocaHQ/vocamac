// UpdateNoticeTests.swift
// VocaMac
//
// Checks that run while the app stays open, and telling the user about the
// version they find.

import XCTest
@testable import VocaMac

@MainActor
private final class FakeUpdateNotifier: UpdateNotifying {
    var accepts = true
    private(set) var notified: [String] = []
    private(set) var clearCount = 0

    func notify(_ info: UpdateInfo) async -> Bool {
        notified.append(info.version)
        return accepts
    }

    func clear() { clearCount += 1 }
}

@MainActor
final class UpdateNoticeTests: XCTestCase {
    private let lastCheckKey = "vocamac.update.lastCheck"
    private let cachedResponseKey = "vocamac.update.cachedResponse"
    private let notifier = FakeUpdateNotifier()

    private func makeChecker() -> UpdateChecker {
        let checker = UpdateChecker(defaults: TestDefaults.store)
        checker.overrideHomebrewInstall = .notInstalled
        checker.notifier = notifier
        return checker
    }

    private func release(_ version: String = "99.0.0") -> GitHubRelease {
        GitHubRelease(
            tagName: "v\(version)", name: "v\(version)", body: "Notes",
            htmlURL: URL(string: "https://example.com")!, prerelease: false, draft: false,
            publishedAt: "2026-01-01T00:00:00Z",
            assets: [GitHubAsset(
                name: "VocaMac-\(version)-arm64.dmg", size: 1,
                browserDownloadURL: URL(string: "https://example.com/dmg")!,
                contentType: "application/x-apple-diskimage", digest: nil
            )]
        )
    }

    private func makeCheckDue() {
        TestDefaults.store.set(Date().timeIntervalSince1970 - 25 * 60 * 60, forKey: lastCheckKey)
    }

    private func cache(_ release: GitHubRelease) throws {
        let json = String(data: try JSONEncoder().encode(release), encoding: .utf8)
        TestDefaults.store.set(json, forKey: cachedResponseKey)
    }

    // MARK: - When a check runs

    func testCheckIsDueOncePerDay() {
        let checker = makeChecker()
        let now = Date()
        XCTAssertTrue(checker.isCheckDue(now: now), "Never checked")
        TestDefaults.store.set(now.timeIntervalSince1970, forKey: lastCheckKey)
        XCTAssertFalse(checker.isCheckDue(now: now.addingTimeInterval(23 * 60 * 60)))
        XCTAssertTrue(checker.isCheckDue(now: now.addingTimeInterval(25 * 60 * 60)))
        XCTAssertTrue(checker.isCheckDue(now: now.addingTimeInterval(-60)), "The clock was set back")
    }

    func testNoCheckBeforeItIsDue() async {
        let checker = makeChecker()
        TestDefaults.store.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        await checker.checkAutomaticallyIfDue { XCTFail("Not due yet"); return self.release() }
        XCTAssertEqual(checker.updateState, .idle)
    }

    func testAppKeptOpenFindsALaterRelease() async {
        let checker = makeChecker()
        await checker.checkAutomaticallyIfDue { self.release("0.0.1") }
        XCTAssertEqual(checker.updateState, .upToDate)
        XCTAssertTrue(notifier.notified.isEmpty)

        makeCheckDue()
        await checker.checkAutomaticallyIfDue { self.release() }
        XCTAssertEqual(checker.activeUpdateInfo?.version, "99.0.0")
        XCTAssertEqual(notifier.notified, ["99.0.0"])
    }

    // MARK: - Failures and work in progress

    func testFailedAutomaticCheckStaysQuietAndIsRetried() async {
        let checker = makeChecker()
        await checker.checkAutomaticallyIfDue { throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(checker.updateState, .idle)
        XCTAssertTrue(checker.isCheckDue())
    }

    func testAutomaticCheckLeavesADownloadAlone() async {
        let checker = makeChecker()
        let ready = UpdateState.readyToInstall(dmgPath: URL(fileURLWithPath: "/tmp/VocaMac.dmg"))
        checker.updateState = ready
        await checker.checkAutomaticallyIfDue { XCTFail("Update already downloaded"); return self.release() }
        XCTAssertEqual(checker.updateState, ready)
    }

    func testDownloadStartedDuringAnAutomaticCheckIsKept() async {
        let checker = makeChecker()
        await checker.checkAutomaticallyIfDue {
            checker.updateState = .verifying
            return self.release()
        }
        XCTAssertEqual(checker.updateState, .verifying)
        XCTAssertTrue(notifier.notified.isEmpty)
    }

    // MARK: - Notification

    func testEachVersionIsAnnouncedOnce() async {
        let checker = makeChecker()
        for version in ["99.0.0", "99.0.0", "99.1.0"] {
            makeCheckDue()
            await checker.checkAutomaticallyIfDue { self.release(version) }
        }
        XCTAssertEqual(notifier.notified, ["99.0.0", "99.1.0"])
    }

    func testNotificationThatWasNotShownIsTriedAgain() async {
        let checker = makeChecker()
        notifier.accepts = false
        await checker.checkAutomaticallyIfDue { self.release() }
        notifier.accepts = true
        makeCheckDue()
        await checker.checkAutomaticallyIfDue { self.release() }
        XCTAssertEqual(notifier.notified, ["99.0.0", "99.0.0"])
    }

    func testVersionFoundByHandIsNotAnnounced() async {
        let checker = makeChecker()
        await checker.checkForUpdates { self.release() }
        makeCheckDue()
        await checker.checkAutomaticallyIfDue { self.release() }
        XCTAssertTrue(notifier.notified.isEmpty)
    }

    func testSkippedVersionIsNotAnnounced() async {
        let checker = makeChecker()
        checker.skipVersion("99.0.0")
        await checker.checkAutomaticallyIfDue { self.release() }
        XCTAssertEqual(checker.updateState, .upToDate)
        XCTAssertTrue(notifier.notified.isEmpty)
    }

    // MARK: - Relaunch

    func testKnownUpdateIsShownAfterARelaunch() async throws {
        try cache(release())
        TestDefaults.store.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        let checker = makeChecker()
        await checker.checkOnLaunchIfNeeded()
        XCTAssertEqual(checker.activeUpdateInfo?.version, "99.0.0")
        XCTAssertEqual(notifier.clearCount, 0)
    }

    func testInstalledOrSkippedUpdateIsNotRestored() async throws {
        TestDefaults.store.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        try cache(release("0.0.1"))
        let updated = makeChecker()
        await updated.checkOnLaunchIfNeeded()
        XCTAssertNil(updated.activeUpdateInfo)
        XCTAssertEqual(notifier.clearCount, 1, "The old notification is taken back")

        try cache(release())
        let skipped = makeChecker()
        skipped.skipVersion("99.0.0")
        skipped.restoreKnownUpdate()
        XCTAssertNil(skipped.activeUpdateInfo)
    }

    func testRestoringKeepsTheFailedInstallMessage() throws {
        try cache(release())
        let checker = makeChecker()
        checker.reportLastInstallResult("failed: disk full")
        let message = checker.updateState
        checker.restoreKnownUpdate()
        XCTAssertEqual(checker.updateState, message)
        XCTAssertEqual(checker.activeUpdateInfo?.version, "99.0.0")
    }
}
