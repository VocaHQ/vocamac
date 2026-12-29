// UpdateChecker.swift
// VocaMac
//
// Checks GitHub Releases for new versions and downloads DMG updates.

import Foundation
import SwiftUI
import AppKit
import CryptoKit

enum UpdateCheckerError: LocalizedError {
    case invalidResponse
    case invalidStatusCode(Int)
    case noDMGAsset
    case failedToMoveDownload
    case checksumMismatch
    case downloadCancelled

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Invalid response from update server"
        case .invalidStatusCode(let statusCode):
            switch statusCode {
            case 403, 429:
                return "The update server is rate-limiting requests right now. Try again later."
            case 404:
                // Shared by the release lookup and the DMG download, so the
                // message has to describe either one being missing.
                return "The update server could not find the release or its download."
            case 500...599:
                return "The update server is having trouble (HTTP \(statusCode)). Try again later."
            default:
                return "Update check failed (HTTP \(statusCode))"
            }
        case .noDMGAsset:
            return "No DMG asset found in latest release"
        case .failedToMoveDownload:
            return "Failed to store downloaded update"
        case .checksumMismatch:
            return "Downloaded update failed integrity verification"
        case .downloadCancelled:
            return "Download was cancelled"
        }
    }
}

@MainActor
final class UpdateChecker: ObservableObject {
    @Published var updateState: UpdateState = .idle

    enum HomebrewInstallOverride {
        case installed(HomebrewInstall)
        case notInstalled
    }

    var homebrewInstall: HomebrewInstall? {
        if let override = overrideHomebrewInstall {
            switch override {
            case .installed(let install):
                return install
            case .notInstalled:
                return nil
            }
        }
        return Self.detectHomebrewInstall(bundlePath: Bundle.main.bundlePath)
    }

    var isHomebrewInstalled: Bool {
        homebrewInstall != nil
    }

    var overrideHomebrewInstall: HomebrewInstallOverride?

    /// Returns the UpdateInfo if the checker is in any active update flow
    /// (available, downloading, verifying, ready to install, or error after a download attempt).
    /// Used to keep banners and sheets visible during the entire update process.
    var activeUpdateInfo: UpdateInfo? {
        switch updateState {
        case .updateAvailable(let info), .updateAvailableViaHomebrew(let info, _):
            return info
        default:
            return lastKnownUpdateInfo
        }
    }

    nonisolated static let supportedHomebrewCaskTokens = ["vocamac", "vocamac-nightly"]

    nonisolated static let defaultHomebrewCaskroomRoots = [
        URL(fileURLWithPath: "/opt/homebrew/Caskroom", isDirectory: true),
        URL(fileURLWithPath: "/usr/local/Caskroom", isDirectory: true)
    ]

    nonisolated static func detectHomebrewInstall(
        bundlePath: String,
        caskroomRoots: [URL] = defaultHomebrewCaskroomRoots,
        fileManager: FileManager = .default
    ) -> HomebrewInstall? {
        let normalizedBundlePath = normalizedPath(bundlePath)

        for caskToken in supportedHomebrewCaskTokens {
            for caskroomRoot in caskroomRoots {
                let caskRoot = caskroomRoot.appendingPathComponent(caskToken, isDirectory: true)
                guard hasHomebrewReceipt(in: caskRoot, fileManager: fileManager) else { continue }

                if isPath(normalizedBundlePath, inside: caskRoot.path) ||
                    caskRootContainsBundlePath(normalizedBundlePath, caskRoot: caskRoot, fileManager: fileManager) {
                    return HomebrewInstall(caskToken: caskToken)
                }
            }
        }

        return nil
    }

    /// Stored when an update is found so views can reference it across state transitions.
    private(set) var lastKnownUpdateInfo: UpdateInfo?

    private let apiURL = URL(string: "https://api.github.com/repos/VocaHQ/vocamac/releases/latest")!
    private let checkInterval: TimeInterval = 24 * 60 * 60
    private let lastCheckKey = "vocamac.update.lastCheck"
    private let skippedVersionKey = "vocamac.update.skippedVersion"

    // MARK: - ETag Cache Keys
    /// Persisted ETag from the last successful GitHub API response.
    /// Sent as `If-None-Match` on subsequent requests so GitHub returns
    /// 304 Not Modified (free — doesn't count against the 60 req/hr limit)
    /// when the latest release hasn't changed.
    private let etagKey = "vocamac.update.etag"
    /// Raw JSON body of the last successful GitHub API response, stored so
    /// we can serve a cached result on 304 without a second network call.
    private let cachedResponseKey = "vocamac.update.cachedResponse"

    /// The last version the user was told about, so each is announced once.
    private let notifiedVersionKey = "vocamac.update.notifiedVersion"

    /// The version put off with "Later", which stays hidden after a relaunch
    /// until the next daily check.
    private let dismissedVersionKey = "vocamac.update.dismissedVersion"

    /// What `reportLastInstallResult` put on screen, so an automatic check
    /// can tell it from an error that a later check settles.
    private var lastInstallFailure: UpdateState?

    /// Counts "Later", so a check that was under way can tell.
    private var dismissals = 0

    /// Announces an update that a check found on its own. Set by AppState.
    var notifier: (any UpdateNotifying)?

    private let defaults: UserDefaults
    private var periodicTimer: Timer?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - Automatic checks

    func checkOnLaunchIfNeeded() async {
        if defaults.string(forKey: dismissedVersionKey) == nil { restoreKnownUpdate() }
        if activeUpdateInfo == nil { notifier?.clear() }
        await checkAutomaticallyIfDue()
    }

    /// Keep checking while the app runs. The timer only asks whether a check
    /// is due, so GitHub is still asked at most once a day, and a check that
    /// failed (offline at login) or came due during sleep runs within the hour.
    func startPeriodicChecks() {
        guard AppDistribution.hasSelfUpdate, periodicTimer == nil else { return }
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.checkAutomaticallyIfDue() }
        }
        timer.tolerance = 10 * 60
        RunLoop.main.add(timer, forMode: .common)
        periodicTimer = timer
    }

    /// Whether a day has passed since GitHub last answered.
    func isCheckDue(now: Date = Date()) -> Bool {
        let elapsed = now.timeIntervalSince1970 - defaults.double(forKey: lastCheckKey)
        // Negative: the clock was set back since.
        return elapsed > checkInterval || elapsed < 0
    }

    func checkAutomaticallyIfDue() async {
        await checkAutomaticallyIfDue(releaseProvider: { try await self.fetchLatestRelease() })
    }

    /// A check the user didn't ask for: it never shows "Checking…" or an
    /// error, and never interrupts a download or an install.
    func checkAutomaticallyIfDue(releaseProvider: () async throws -> GitHubRelease) async {
        // The App Store build is updated by the App Store; it never asks GitHub.
        guard AppDistribution.hasSelfUpdate, isCheckDue(), allowsAutomaticCheck else { return }
        let dismissalsBefore = dismissals
        do {
            let release = try await releaseProvider()
            // The user may have started a check or a download meanwhile.
            guard allowsAutomaticCheck else { return }
            defaults.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
            // Or put off this very version.
            if dismissals != dismissalsBefore,
               defaults.string(forKey: dismissedVersionKey) == normalizeVersion(release.tagName) { return }
            defaults.removeObject(forKey: dismissedVersionKey)
            if showsFailedInstall, isOffered(release), isKnownUpdate(release) {
                // Keep the advice on screen; the menu still offers the update.
                lastKnownUpdateInfo = buildUpdateInfo(from: release) ?? lastKnownUpdateInfo
            } else {
                try apply(release)
            }
        } catch {
            VocaLogger.warning(.updateChecker, "Automatic update check failed: \(error.localizedDescription)")
            return
        }
        guard let info = lastKnownUpdateInfo, let notifier,
              defaults.string(forKey: notifiedVersionKey) != info.version else { return }
        // macOS may hold this for its permission question; the user can skip or
        // put off the update meanwhile.
        let isStillNews: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.lastKnownUpdateInfo == info && self.defaults.string(forKey: self.notifiedVersionKey) != info.version
        }
        if await notifier.notify(info, ifStill: isStillNews) {
            defaults.set(info.version, forKey: notifiedVersionKey)
        }
    }

    private var allowsAutomaticCheck: Bool {
        switch updateState {
        case .idle, .upToDate, .updateAvailable, .updateAvailableViaHomebrew, .error, .installFailed: return true
        case .checking, .downloading, .verifying, .readyToInstall, .installing: return false
        }
    }

    /// Whether the user is being told an install failed and what to do.
    private var showsFailedInstall: Bool {
        if case .installFailed = updateState { return true }
        return updateState == lastInstallFailure
    }

    /// Whether `release` is the update a failed install was about. After a
    /// relaunch without a cached release nothing is known, and it must be.
    private func isKnownUpdate(_ release: GitHubRelease) -> Bool {
        lastKnownUpdateInfo.map { $0.version == normalizeVersion(release.tagName) } ?? true
    }

    /// Show the update the last answer from GitHub held. Checks run once a
    /// day, so after a relaunch a known update stayed hidden until the next.
    func restoreKnownUpdate() {
        guard AppDistribution.hasSelfUpdate, activeUpdateInfo == nil,
              let data = defaults.string(forKey: cachedResponseKey)?.data(using: .utf8),
              let release = try? JSONDecoder().decode(GitHubRelease.self, from: data),
              isOffered(release), let info = buildUpdateInfo(from: release) else { return }
        lastKnownUpdateInfo = info
        // Leave a message such as a failed install on screen.
        switch updateState {
        case .idle, .upToDate: showAvailable(info)
        default: break
        }
    }

    // MARK: - Checks the user asked for

    func checkForUpdates() async {
        await checkForUpdates(releaseProvider: { try await self.fetchLatestRelease() })
    }

    func checkForUpdates(releaseProvider: () async throws -> GitHubRelease) async {
        guard AppDistribution.hasSelfUpdate, updateState != .checking, !isInstalling else { return }
        updateState = .checking

        do {
            let release = try await releaseProvider()
            defaults.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
            try apply(release)
            // The user is looking at it: no notification later, and none left
            // over from an older version.
            notifier?.clear()
            defaults.removeObject(forKey: dismissedVersionKey)
            if let info = lastKnownUpdateInfo {
                defaults.set(info.version, forKey: notifiedVersionKey)
            }
        } catch {
            updateState = .error(error.localizedDescription)
            VocaLogger.error(.updateChecker, "Update check failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Result of a check

    /// Newer than this app, and not a version the user chose to skip.
    private func isOffered(_ release: GitHubRelease) -> Bool {
        let remoteVersion = normalizeVersion(release.tagName)
        return defaults.string(forKey: skippedVersionKey) != remoteVersion
            && isNewerVersion(remote: remoteVersion, current: normalizeVersion(currentAppVersion()))
    }

    /// Offers `release`, or, when it isn't newer or the user skipped it, takes
    /// back an earlier offer and its notification. Throws when it is on offer
    /// but has no DMG for this Mac.
    private func apply(_ release: GitHubRelease) throws {
        guard isOffered(release) else {
            lastKnownUpdateInfo = nil
            updateState = .upToDate
            notifier?.clear()
            return
        }
        guard let info = buildUpdateInfo(from: release) else {
            throw UpdateCheckerError.noDMGAsset
        }
        lastKnownUpdateInfo = info
        showAvailable(info)
    }

    /// Puts `info` on offer the way this copy updates: in the app, or with the
    /// `brew` command when Homebrew installed it.
    private func showAvailable(_ info: UpdateInfo) {
        if let homebrewInstall {
            updateState = .updateAvailableViaHomebrew(info: info, install: homebrewInstall)
            VocaLogger.info(.updateChecker, "Update available via Homebrew cask \(homebrewInstall.caskToken): \(info.tagName)")
        } else {
            updateState = .updateAvailable(info)
            VocaLogger.info(.updateChecker, "Update available: \(info.tagName)")
        }
    }

    func downloadUpdate(_ info: UpdateInfo) async {
        guard AppDistribution.hasSelfUpdate else { return }
        // Clean up any previously downloaded VocaMac DMGs in temp
        cleanupStaleDMGs()
        updateState = .downloading(progress: 0, bytesDownloaded: 0, totalBytes: Int64(info.dmgSize), estimatedSecondsRemaining: 0)
        VocaLogger.info(.updateChecker, "Starting download: \(info.dmgURL)")

        do {
            let fileURL = try await downloadDMG(from: info.dmgURL, totalSize: Int64(info.dmgSize), expectedSHA256: info.sha256)
            updateState = .readyToInstall(dmgPath: fileURL)
            VocaLogger.info(.updateChecker, "Update downloaded: \(fileURL.lastPathComponent)")
        } catch {
            updateState = .error(error.localizedDescription)
            VocaLogger.error(.updateChecker, "Update download failed: \(error.localizedDescription)")
        }
    }

    func openDMG(at url: URL) {
        NSWorkspace.shared.open(url)
    }

#if !APP_STORE
    /// Replaces this app with the downloaded update and relaunches it.
    var installer = UpdateInstaller()
#endif

    /// Verify and stage the update, then quit so the helper can swap it in
    /// and relaunch. On failure nothing has changed and the DMG can still be
    /// opened by hand.
    /// Whether a dictation is recording or being transcribed. Quitting then
    /// would lose it. Set by AppState.
    var isDictationBusy: () -> Bool = { false }

    /// How long a finished stage waits for a dictation to end before giving up.
    var busyWaitSeconds: TimeInterval = 60

    var isInstalling: Bool {
        if case .installing = updateState { return true }
        return false
    }

    func installAndRelaunch(dmgPath: URL) async {
#if !APP_STORE
        // A second click while staging would start a second helper.
        guard !isInstalling else { return }
        updateState = .installing
        do {
            let staged = try await installer.stage(dmg: dmgPath)
            // A dictation may have started while the update was staged.
            // Wait for it; quitting would cut it off.
            let deadline = Date().addingTimeInterval(busyWaitSeconds)
            while isDictationBusy(), Date() < deadline {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            guard !isDictationBusy() else {
                try? FileManager.default.removeItem(at: staged.stagedAppURL)
                throw UpdateInstallError.dictationInProgress
            }
            // No await from here to terminate: nothing can start in between.
            _ = try installer.launchSwapHelper(for: staged)
            VocaLogger.info(.updateChecker, "Installing \(staged.version) and relaunching")
            try? FileManager.default.removeItem(at: dmgPath)
            NSApp.terminate(nil)
        } catch {
            let message = error.localizedDescription
            VocaLogger.warning(.updateChecker, "In-place install stopped: \(message)")
            updateState = .installFailed(dmgPath: dmgPath, message: message)
        }
#endif
    }

    /// Report what the last in-place install's helper did, once.
    func reportLastInstallResult(_ result: String? = UpdateChecker.consumeLastInstallResult()) {
        guard let result else { return }
        if result.hasPrefix("failed") {
            VocaLogger.error(.updateChecker, "Last update: \(result)")
            let reason = result.dropFirst("failed: ".count)
            let failure = UpdateState.error("The last update didn't install: \(reason). Download it again or install from the DMG.")
            updateState = failure
            lastInstallFailure = failure
        } else {
            VocaLogger.info(.updateChecker, "Last update: \(result)")
        }
    }

    /// The outcome the last in-place install's helper left for this launch.
    /// The App Store build never installs in place, so it has none.
    nonisolated static func consumeLastInstallResult() -> String? {
#if APP_STORE
        nil
#else
        UpdateInstaller.consumeResult()
#endif
    }

    func skipVersion(_ version: String) {
        defaults.set(version, forKey: skippedVersionKey)
        // A newer one may have arrived while the window showed this one.
        if let known = lastKnownUpdateInfo, known.version != version { return }
        lastKnownUpdateInfo = nil
        updateState = .upToDate
        notifier?.clear()
    }

    /// "Later" for the version a window shows.
    func dismiss(_ version: String) {
        // A newer one may have arrived while the window showed this one.
        if let known = lastKnownUpdateInfo, known.version != version { return }
        dismissals += 1
        defaults.set(version, forKey: dismissedVersionKey)
        lastKnownUpdateInfo = nil
        updateState = .idle
        notifier?.clear()
    }

    func normalizeVersion(_ version: String) -> String {
        var normalized = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("v") {
            normalized.removeFirst()
        }

        let parts = normalized.split(separator: ".").map(String.init)
        switch parts.count {
        case 0:
            return "0.0.0"
        case 1:
            return "\(parts[0]).0.0"
        case 2:
            return "\(parts[0]).\(parts[1]).0"
        default:
            return "\(parts[0]).\(parts[1]).\(parts[2])"
        }
    }

    func isNewerVersion(remote: String, current: String) -> Bool {
        func parse(_ version: String) -> (Int, Int, Int) {
            // "1.2.3-beta" compares as 1.2.3, not 1.2.0: read each component's
            // leading digits and ignore any pre-release or build suffix.
            let values = version.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
            let major = values.indices.contains(0) ? values[0] : 0
            let minor = values.indices.contains(1) ? values[1] : 0
            let patch = values.indices.contains(2) ? values[2] : 0
            return (major, minor, patch)
        }

        return parse(remote) > parse(current)
    }

    private func currentAppVersion() -> String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    private func fetchLatestRelease() async throws -> GitHubRelease {
        let appVersion = currentAppVersion()
        var request = URLRequest(url: apiURL)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("VocaMac/\(appVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        // Send cached ETag so GitHub returns 304 Not Modified (rate-limit free)
        // when the release hasn't changed since our last check.
        if let cachedETag = defaults.string(forKey: etagKey) {
            request.setValue(cachedETag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw UpdateCheckerError.invalidResponse
        }

        switch httpResponse.statusCode {
        case 200:
            // Fresh response — persist ETag and body for future conditional requests
            if let newETag = httpResponse.value(forHTTPHeaderField: "ETag") {
                defaults.set(newETag, forKey: etagKey)
            }
            if let jsonString = String(data: data, encoding: .utf8) {
                defaults.set(jsonString, forKey: cachedResponseKey)
            }
            VocaLogger.debug(.updateChecker, "GitHub API: 200 OK — fresh release data received")
            return try JSONDecoder().decode(GitHubRelease.self, from: data)

        case 304:
            // Not Modified — serve from cache, no rate-limit cost
            VocaLogger.debug(.updateChecker, "GitHub API: 304 Not Modified — serving cached release")
            guard let cachedJSON = defaults.string(forKey: cachedResponseKey),
                  let cachedData = cachedJSON.data(using: .utf8) else {
                // Cache miss despite 304 (e.g. UserDefaults cleared) — clear ETag and retry next time
                defaults.removeObject(forKey: etagKey)
                throw UpdateCheckerError.invalidResponse
            }
            return try JSONDecoder().decode(GitHubRelease.self, from: cachedData)

        default:
            throw UpdateCheckerError.invalidStatusCode(httpResponse.statusCode)
        }
    }

    private func buildUpdateInfo(from release: GitHubRelease) -> UpdateInfo? {
        guard let dmgAsset = release.assets.first(where: { $0.name.hasSuffix(".dmg") && $0.name.contains("arm64") }) else {
            return nil
        }

        let sha256: String?
        if let digest = dmgAsset.digest, digest.hasPrefix("sha256:") {
            sha256 = String(digest.dropFirst("sha256:".count))
        } else {
            sha256 = nil
        }

        return UpdateInfo(
            version: normalizeVersion(release.tagName),
            tagName: release.tagName,
            releaseNotes: release.body,
            releasePageURL: release.htmlURL,
            dmgURL: dmgAsset.browserDownloadURL,
            dmgSize: dmgAsset.size,
            sha256: sha256
        )
    }

    private nonisolated static func hasHomebrewReceipt(in caskRoot: URL, fileManager: FileManager) -> Bool {
        let receipt = caskRoot
            .appendingPathComponent(".metadata", isDirectory: true)
            .appendingPathComponent("INSTALL_RECEIPT.json")
        return fileManager.fileExists(atPath: receipt.path)
    }

    private nonisolated static func caskRootContainsBundlePath(
        _ bundlePath: String,
        caskRoot: URL,
        fileManager: FileManager
    ) -> Bool {
        let versionDirectories = (try? fileManager.contentsOfDirectory(
            at: caskRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        for versionDirectory in versionDirectories {
            let stagedApp = versionDirectory.appendingPathComponent("VocaMac.app", isDirectory: true)
            guard fileManager.fileExists(atPath: stagedApp.path) else { continue }

            let stagedPath = normalizedPath(stagedApp.path)
            let resolvedPath = normalizedPath(stagedApp.resolvingSymlinksInPath().path)
            if stagedPath == bundlePath || resolvedPath == bundlePath {
                return true
            }
        }

        return false
    }

    private nonisolated static func isPath(_ path: String, inside directoryPath: String) -> Bool {
        let normalizedDirectoryPath = normalizedPath(directoryPath)
        return path == normalizedDirectoryPath || path.hasPrefix(normalizedDirectoryPath + "/")
    }

    private nonisolated static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    // MARK: - Download with Progress

    /// Remove any leftover VocaMac DMG files from the temp directory.
    private func cleanupStaleDMGs() {
        let tmpDir = FileManager.default.temporaryDirectory
        if let contents = try? FileManager.default.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil) {
            for file in contents where file.pathExtension == "dmg" && file.lastPathComponent.contains("VocaMac") {
                try? FileManager.default.removeItem(at: file)
                VocaLogger.debug(.updateChecker, "Cleaned up stale DMG: \(file.lastPathComponent)")
            }
        }
    }

    /// Downloads a DMG using AsyncStream-bridged delegate for real-time progress.
    private func downloadDMG(from url: URL, totalSize: Int64, expectedSHA256: String?) async throws -> URL {
        let delegate = DownloadDelegate()
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)

        let task = session.downloadTask(with: url)
        task.resume()

        let startTime = Date()
        var fileURL: URL?

        // Leaving the progress loop alone doesn't stop URLSession; cancel the
        // transfer itself so a cancelled update stops using the network.
        try await withTaskCancellationHandler {
            for await event in delegate.events {
                switch event {
                case .progress(let bytesWritten, let totalExpected):
                    let total = totalExpected > 0 ? totalExpected : totalSize
                    let fraction = total > 0 ? Double(bytesWritten) / Double(total) : 0
                    let elapsed = Date().timeIntervalSince(startTime)
                    let speed = elapsed > 0 ? Double(bytesWritten) / elapsed : 0
                    let remaining = speed > 0 ? Double(total - bytesWritten) / speed : 0
                    updateState = .downloading(
                        progress: min(fraction, 1.0),
                        bytesDownloaded: bytesWritten,
                        totalBytes: total,
                        estimatedSecondsRemaining: remaining
                    )
                case .completed(let url):
                    fileURL = url
                case .failed(let error):
                    session.finishTasksAndInvalidate()
                    throw error
                }
            }
        } onCancel: {
            task.cancel()
        }

        session.finishTasksAndInvalidate()

        if Task.isCancelled, let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        guard !Task.isCancelled, let downloadedFile = fileURL else {
            throw UpdateCheckerError.downloadCancelled
        }

        // Verify SHA-256
        if let expectedSHA256 {
            updateState = .verifying
            VocaLogger.info(.updateChecker, "Verifying SHA-256 checksum...")
            let data = try Data(contentsOf: downloadedFile, options: .mappedIfSafe)
            let hash = SHA256.hash(data: data)
            let actualSHA256 = hash.compactMap { String(format: "%02x", $0) }.joined()
            guard expectedSHA256.lowercased() == actualSHA256.lowercased() else {
                try? FileManager.default.removeItem(at: downloadedFile)
                throw UpdateCheckerError.checksumMismatch
            }
        } else {
            // GitHub has published `digest` on release assets since 2025, so
            // this should not happen. Refusing the update would strand users
            // on an old build over a missing API field, and Gatekeeper still
            // checks the notarized signature when the DMG is opened — but a
            // skipped verification must at least be visible in diagnostics.
            VocaLogger.warning(
                .updateChecker,
                "Release asset published no SHA-256 digest; installing without checksum verification"
            )
        }

        // Move to final location
        let destinationURL = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: destinationURL)

        do {
            try FileManager.default.moveItem(at: downloadedFile, to: destinationURL)
        } catch {
            throw UpdateCheckerError.failedToMoveDownload
        }

        return destinationURL
    }
}

// MARK: - Download Events

private enum DownloadEvent {
    case progress(bytesWritten: Int64, totalBytes: Int64)
    case completed(URL)
    case failed(Error)
}

/// URLSession download delegate that bridges callbacks to an AsyncStream.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let events: AsyncStream<DownloadEvent>
    private let continuation: AsyncStream<DownloadEvent>.Continuation

    override init() {
        let (stream, cont) = AsyncStream.makeStream(of: DownloadEvent.self)
        self.events = stream
        self.continuation = cont
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Move file before URLSession deletes it
        let savedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".dmg")
        do {
            try FileManager.default.moveItem(at: location, to: savedURL)

            if let httpResponse = downloadTask.response as? HTTPURLResponse,
               httpResponse.statusCode != 200 {
                // The body is an error page, not the DMG.
                try? FileManager.default.removeItem(at: savedURL)
                continuation.yield(.failed(UpdateCheckerError.invalidStatusCode(httpResponse.statusCode)))
            } else {
                continuation.yield(.completed(savedURL))
            }
        } catch {
            continuation.yield(.failed(UpdateCheckerError.failedToMoveDownload))
        }
        continuation.finish()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            continuation.yield(.failed(error))
            continuation.finish()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        continuation.yield(.progress(bytesWritten: totalBytesWritten, totalBytes: totalBytesExpectedToWrite))
    }
}
