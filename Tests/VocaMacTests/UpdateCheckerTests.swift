// UpdateCheckerTests.swift
// VocaMac Tests

import XCTest
@testable import VocaMac

final class UpdateCheckerTests: XCTestCase {
    @MainActor
    func testNormalizeVersionStripsVPrefix() {
        let checker = UpdateChecker()
        XCTAssertEqual(checker.normalizeVersion("v0.4.0"), "0.4.0")
    }

    @MainActor
    func testNormalizeVersionPadsMissingSegments() {
        let checker = UpdateChecker()
        XCTAssertEqual(checker.normalizeVersion("1"), "1.0.0")
        XCTAssertEqual(checker.normalizeVersion("1.2"), "1.2.0")
    }

    @MainActor
    func testVersionComparisonHandlesTwoDigitMinor() {
        let checker = UpdateChecker()
        XCTAssertTrue(checker.isNewerVersion(remote: "0.10.0", current: "0.9.0"))
        XCTAssertFalse(checker.isNewerVersion(remote: "0.9.0", current: "0.10.0"))
    }

    @MainActor
    func testVersionComparisonIgnoresPreReleaseSuffixes() {
        let checker = UpdateChecker()
        // Previously read as 1.2.0, so it looked older than 1.2.1.
        XCTAssertTrue(checker.isNewerVersion(remote: "1.2.3-beta", current: "1.2.1"))
        XCTAssertFalse(checker.isNewerVersion(remote: "1.2.3-beta", current: "1.2.3"))
    }

    func testGitHubReleaseDecoding() throws {
        let json = #"{"tag_name":"v0.4.0","name":"v0.4.0-beta","body":"Release notes","html_url":"https://github.com/VocaHQ/vocamac/releases/tag/v0.4.0","prerelease":false,"draft":false,"published_at":"2026-04-10T18:46:58Z","assets":[{"name":"VocaMac-0.4.0-arm64.dmg","size":1234,"browser_download_url":"https://github.com/VocaHQ/vocamac/releases/download/v0.4.0/VocaMac-0.4.0-arm64.dmg","content_type":"application/x-apple-diskimage","digest":"sha256:abc123"}]}"#

        let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
        XCTAssertEqual(release.tagName, "v0.4.0")
        XCTAssertEqual(release.assets.count, 1)
        XCTAssertEqual(release.assets.first?.name, "VocaMac-0.4.0-arm64.dmg")
    }

    func testDetectHomebrewInstallFromCaskroomSymlink() throws {
        let fixture = try makeHomebrewFixture(caskToken: "vocamac", version: "0.6.2")

        let install = UpdateChecker.detectHomebrewInstall(
            bundlePath: fixture.appBundle.path,
            caskroomRoots: [fixture.caskroomRoot]
        )

        XCTAssertEqual(install?.caskToken, "vocamac")
        XCTAssertEqual(install?.upgradeCommand, "brew upgrade --cask vocamac")
    }

    func testDetectHomebrewInstallPreservesNightlyCaskToken() throws {
        let fixture = try makeHomebrewFixture(caskToken: "vocamac-nightly", version: "nightly")

        let install = UpdateChecker.detectHomebrewInstall(
            bundlePath: fixture.appBundle.path,
            caskroomRoots: [fixture.caskroomRoot]
        )

        XCTAssertEqual(install?.caskToken, "vocamac-nightly")
        XCTAssertEqual(install?.upgradeCommand, "brew upgrade --cask vocamac-nightly")
    }

    func testDetectHomebrewInstallRequiresReceipt() throws {
        let fixture = try makeHomebrewFixture(caskToken: "vocamac", version: "0.6.2", writeReceipt: false)

        let install = UpdateChecker.detectHomebrewInstall(
            bundlePath: fixture.appBundle.path,
            caskroomRoots: [fixture.caskroomRoot]
        )

        XCTAssertNil(install)
    }

    @MainActor
    func testCheckForUpdatesTransitionsToHomebrewStateWhenInstalledViaHomebrew() async {
        let checker = UpdateChecker()
        checker.overrideHomebrewInstall = .installed(HomebrewInstall(caskToken: "vocamac-nightly"))

        let mockRelease = GitHubRelease(
            tagName: "v99.99.99",
            name: "v99.99.99",
            body: "Test release",
            htmlURL: URL(string: "https://example.com")!,
            prerelease: false,
            draft: false,
            publishedAt: "2026-01-01T00:00:00Z",
            assets: [
                GitHubAsset(
                    name: "VocaMac-99.99.99-arm64.dmg",
                    size: 1234,
                    browserDownloadURL: URL(string: "https://example.com/dmg")!,
                    contentType: "application/x-apple-diskimage",
                    digest: nil
                )
            ]
        )

        await checker.checkForUpdates(releaseProvider: { mockRelease })

        if case .updateAvailableViaHomebrew(let info, let install) = checker.updateState {
            XCTAssertEqual(info.tagName, "v99.99.99")
            XCTAssertEqual(install.caskToken, "vocamac-nightly")
        } else {
            XCTFail("Expected .updateAvailableViaHomebrew but got \(String(describing: checker.updateState))")
        }
    }

    @MainActor
    func testCheckForUpdatesTransitionsToUpdateAvailableWhenNotHomebrew() async {
        let checker = UpdateChecker()
        checker.overrideHomebrewInstall = .notInstalled

        let mockRelease = GitHubRelease(
            tagName: "v99.99.99",
            name: "v99.99.99",
            body: "Test release",
            htmlURL: URL(string: "https://example.com")!,
            prerelease: false,
            draft: false,
            publishedAt: "2026-01-01T00:00:00Z",
            assets: [
                GitHubAsset(
                    name: "VocaMac-99.99.99-arm64.dmg",
                    size: 1234,
                    browserDownloadURL: URL(string: "https://example.com/dmg")!,
                    contentType: "application/x-apple-diskimage",
                    digest: nil
                )
            ]
        )

        await checker.checkForUpdates(releaseProvider: { mockRelease })

        if case .updateAvailable(let info) = checker.updateState {
            XCTAssertEqual(info.tagName, "v99.99.99")
        } else {
            XCTFail("Expected .updateAvailable but got \(String(describing: checker.updateState))")
        }
    }

    func testInvalidStatusCodeRateLimitMessage() {
        for code in [403, 429] {
            XCTAssertEqual(
                UpdateCheckerError.invalidStatusCode(code).errorDescription,
                "The update server is rate-limiting requests right now. Try again later."
            )
        }
    }

    func testInvalidStatusCodeNotFoundMessage() {
        // 404 is shared between the release lookup and the DMG download, so
        // the message must describe either one being missing.
        XCTAssertEqual(
            UpdateCheckerError.invalidStatusCode(404).errorDescription,
            "The update server could not find the release or its download."
        )
    }

    func testInvalidStatusCodeServerErrorMessage() {
        for code in [500, 503, 599] {
            XCTAssertEqual(
                UpdateCheckerError.invalidStatusCode(code).errorDescription,
                "The update server is having trouble (HTTP \(code)). Try again later."
            )
        }
    }

    func testInvalidStatusCodeFallbackMessage() {
        for code in [400, 418] {
            XCTAssertEqual(
                UpdateCheckerError.invalidStatusCode(code).errorDescription,
                "Update check failed (HTTP \(code))"
            )
        }
    }

    private func makeHomebrewFixture(
        caskToken: String,
        version: String,
        writeReceipt: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> (caskroomRoot: URL, appBundle: URL) {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("VocaMacTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let caskroomRoot = root.appendingPathComponent("Caskroom", isDirectory: true)
        let appBundle = root
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("VocaMac.app", isDirectory: true)
        let caskRoot = caskroomRoot.appendingPathComponent(caskToken, isDirectory: true)
        let metadataRoot = caskRoot.appendingPathComponent(".metadata", isDirectory: true)
        let versionRoot = caskRoot.appendingPathComponent(version, isDirectory: true)
        let stagedApp = versionRoot.appendingPathComponent("VocaMac.app", isDirectory: true)

        addTeardownBlock {
            try? fileManager.removeItem(at: root)
        }

        try fileManager.createDirectory(at: appBundle, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: metadataRoot, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: versionRoot, withIntermediateDirectories: true)
        if writeReceipt {
            let receipt = metadataRoot.appendingPathComponent("INSTALL_RECEIPT.json")
            try Data(#"{"uninstall_artifacts":[{"app":["VocaMac.app"]}]}"#.utf8).write(to: receipt)
        }
        try fileManager.createSymbolicLink(at: stagedApp, withDestinationURL: appBundle)

        XCTAssertTrue(fileManager.fileExists(atPath: appBundle.path), file: file, line: line)
        return (caskroomRoot, appBundle)
    }
}

/// Checks that run while the app stays open, and telling the user about the
/// version they find.
@MainActor
final class UpdateCheckerAutomaticTests: XCTestCase {
    private let lastCheckKey = "vocamac.update.lastCheck"
    private let cachedResponseKey = "vocamac.update.cachedResponse"
    private let notifier = MockUpdateNotifier()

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

    func testLaterLastsUntilTheNextDailyCheck() async throws {
        try cache(release())
        TestDefaults.store.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        let first = makeChecker()
        await first.checkOnLaunchIfNeeded()
        first.dismiss("99.0.0")

        let relaunched = makeChecker()
        await relaunched.checkOnLaunchIfNeeded()
        XCTAssertNil(relaunched.activeUpdateInfo)
        // Clicking the notification still opens it.
        relaunched.restoreKnownUpdate()
        XCTAssertNotNil(relaunched.activeUpdateInfo)

        let nextDay = makeChecker()
        makeCheckDue()
        await nextDay.checkAutomaticallyIfDue { self.release() }
        XCTAssertNotNil(nextDay.activeUpdateInfo)
    }

    // MARK: - Failed installs

    func testACheckKeepsTheFailedInstallMessage() async {
        let checker = makeChecker()
        checker.reportLastInstallResult("failed: disk full")
        let message = checker.updateState
        await checker.checkAutomaticallyIfDue { self.release() }
        XCTAssertEqual(checker.updateState, message)
        XCTAssertEqual(checker.activeUpdateInfo?.version, "99.0.0")
    }

    func testANewerVersionReplacesAFailedInstall() async {
        let checker = makeChecker()
        await checker.checkAutomaticallyIfDue { self.release() }
        let failed = UpdateState.installFailed(dmgPath: URL(fileURLWithPath: "/tmp/VocaMac.dmg"), message: "No")
        checker.updateState = failed
        makeCheckDue()
        await checker.checkAutomaticallyIfDue { self.release() }
        XCTAssertEqual(checker.updateState, failed, "The same version: keep the way to open the DMG")
        makeCheckDue()
        await checker.checkAutomaticallyIfDue { self.release("99.1.0") }
        XCTAssertEqual(checker.activeUpdateInfo?.version, "99.1.0")
        XCTAssertNotEqual(checker.updateState, failed)
    }

    func testALaterCheckClearsAnOrdinaryError() async {
        let checker = makeChecker()
        await checker.checkForUpdates { throw URLError(.notConnectedToInternet) }
        await checker.checkAutomaticallyIfDue { self.release("0.0.1") }
        XCTAssertEqual(checker.updateState, .upToDate)
    }

    // MARK: - Changes while waiting

    func testNoNotificationForAnUpdatePutOffWhileMacOSAsks() async {
        let checker = makeChecker()
        notifier.whileAsking = { checker.dismiss("99.0.0") }
        await checker.checkAutomaticallyIfDue { self.release() }
        XCTAssertTrue(notifier.notified.isEmpty)
    }

    func testWithdrawnReleaseTakesItsNotificationBack() async {
        let checker = makeChecker()
        await checker.checkAutomaticallyIfDue { self.release() }
        makeCheckDue()
        await checker.checkAutomaticallyIfDue { self.release("0.0.1") }
        XCTAssertEqual(notifier.clearCount, 1)
        XCTAssertNil(checker.activeUpdateInfo)
    }

    func testSkippingAnOlderVersionKeepsTheNewerOffer() async {
        let checker = makeChecker()
        await checker.checkAutomaticallyIfDue { self.release("99.1.0") }
        checker.skipVersion("99.0.0")
        XCTAssertEqual(checker.activeUpdateInfo?.version, "99.1.0")
    }

    func testLaterOnAnOlderVersionKeepsTheNewerOffer() async {
        let checker = makeChecker()
        await checker.checkAutomaticallyIfDue { self.release("99.1.0") }
        checker.dismiss("99.0.0")
        XCTAssertEqual(checker.activeUpdateInfo?.version, "99.1.0")
    }

    func testLaterDuringACheckForTheSameVersionHolds() async {
        let checker = makeChecker()
        await checker.checkAutomaticallyIfDue { self.release() }
        makeCheckDue()
        await checker.checkAutomaticallyIfDue {
            checker.dismiss("99.0.0")
            return self.release()
        }
        XCTAssertNil(checker.activeUpdateInfo)
        XCTAssertFalse(checker.isCheckDue())
    }

    func testNoNotificationAfterAManualCheckWhileMacOSAsks() async {
        let checker = makeChecker()
        // What a check by hand records.
        notifier.whileAsking = { TestDefaults.store.set("99.0.0", forKey: "vocamac.update.notifiedVersion") }
        await checker.checkAutomaticallyIfDue { self.release() }
        XCTAssertTrue(notifier.notified.isEmpty)
    }

    func testAWithdrawnUpdateIsNotOfferedAfterItsInstallFailed() async {
        for latest in ["98.0.0", "0.0.1"] {
            let checker = makeChecker()
            makeCheckDue()
            await checker.checkAutomaticallyIfDue { self.release() }
            checker.updateState = .installFailed(dmgPath: URL(fileURLWithPath: "/tmp/VocaMac.dmg"), message: "No")
            makeCheckDue()
            await checker.checkAutomaticallyIfDue { self.release(latest) }
            XCTAssertEqual(checker.activeUpdateInfo?.version, latest == "98.0.0" ? latest : nil)
            if case .installFailed = checker.updateState { XCTFail("Its DMG is the withdrawn version") }
        }
    }
}
