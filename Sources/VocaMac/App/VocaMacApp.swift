// VocaMacApp.swift
// VocaMac
//
// Main entry point for the VocaMac application.
// Configures the app as a menu bar-only application (no Dock icon).

import SwiftUI

extension Notification.Name {
    static let vocaOpenURL = Notification.Name("com.vocamac.open-url")
    static let showOnboarding = Notification.Name("com.vocamac.showOnboarding")
    /// Posted when the user clicks the notification about a new version.
    static let vocaShowUpdate = Notification.Name("com.vocamac.showUpdate")
}

final class VocaApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        UpdateNotifier.shared.install()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            NotificationCenter.default.post(name: .vocaOpenURL, object: url)
        }
    }
}

/// Manages VocaMac's main window (sidebar pages and the Settings sheet)
/// for a menu-bar-only app.
@MainActor
final class SettingsWindowManager: ObservableObject {
    /// Shared instance. The deep-link observer in `VocaMacApp.init` reads
    /// this manager before its `@StateObject` is installed on a view, and
    /// every such access builds a new manager that is released as soon as
    /// the call returns — so a link would open a second window instead of
    /// focusing the open one, and the close observer token would die with
    /// the manager, leaving the Dock icon behind.
    static let shared = SettingsWindowManager()

    private var settingsWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?

    /// Page to show when the window appears, in the `SettingsPage`
    /// vocabulary (mapped to a sidebar page or a Settings sheet page by
    /// `CalmNavigation`). Survives first-open timing. The window also honors
    /// `AppState.requestedSettingsPage`.
    @Published private(set) var requestedPage: SettingsPage?

    /// Pair-phone sheet to present when Gateway settings appears.
    @Published private(set) var pendingPairingPresentation = false

    func open(appState: AppState, page: SettingsPage? = nil, showPairing: Bool = false) {
        if let target = page ?? (showPairing ? SettingsPage.gateway : nil) {
            recordOpenRequest(page: target, showPairing: showPairing)
            appState.requestSettingsPage(target)
        }

        // If window already exists, just bring it to front
        if let window = settingsWindow {
            restoreUsableFrame(window)
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // The v3 window: sidebar pages, with Settings as a sheet inside it.
        let windowView = CalmWindowView()
            .environmentObject(appState)
            .environmentObject(self)
        let defaultSize = SettingsWindowGeometry.defaultContentSize

        // Create a new window
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "VocaMac"
        // Content runs up under a transparent title bar, so the frame-coloured
        // sidebar reaches the top edge with the traffic lights sitting in it.
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = CalmNSColor.frame
        let hostingController = NSHostingController(rootView: windowView)
        hostingController.sizingOptions = []
        window.contentViewController = hostingController
        // Room for the Settings sheet (1000 × 680), clamped to a small
        // screen; the sheet shrinks with a window smaller than that.
        let visibleFrame = NSScreen.main?.visibleFrame
        window.contentMinSize = SettingsWindowGeometry.minimumContentSize(forVisibleFrame: visibleFrame)
        // With automatic hosting sizing disabled, attaching the controller
        // can collapse the initial window to its 1-point intrinsic width.
        // Establish the default again before applying a saved frame.
        window.setContentSize(SettingsWindowGeometry.openingContentSize(forVisibleFrame: visibleFrame))
        window.autorecalculatesKeyViewLoop = true
        if !window.setFrameUsingName(SettingsWindowGeometry.frameAutosaveName) { window.center() }
        restoreUsableFrame(window)
        window.setFrameAutosaveName(SettingsWindowGeometry.frameAutosaveName)
        // The old Settings window's frame is never used again.
        for name in SettingsWindowGeometry.retiredFrameAutosaveNames {
            UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(name)")
        }
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)

        self.settingsWindow = window

        // Show in the Dock so the window can take focus.
        DockVisibilityCoordinator.shared.windowDidOpen()
        NSApp.activate(ignoringOtherApps: true)

        // Held so it can be removed on close — a block-based observer lives
        // until its token is released, so opening repeatedly would otherwise
        // stack up observers.
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak appState] _ in
            MainActor.assumeIsolated {
                // A test dictation started in General stops with the window.
                if let appState { Task { @MainActor in await appState.stopSettingsTestDictation() } }
                guard let self else { return }
                self.settingsWindow = nil
                if let observer = self.closeObserver {
                    NotificationCenter.default.removeObserver(observer)
                    self.closeObserver = nil
                }
                DockVisibilityCoordinator.shared.windowDidClose()
            }
        }
    }

    /// Stores a sidebar page and/or pair-phone request until Settings consumes it.
    func recordOpenRequest(page: SettingsPage? = nil, showPairing: Bool = false) {
        if let page {
            requestedPage = page
        }
        if showPairing {
            pendingPairingPresentation = true
            if requestedPage == nil {
                requestedPage = .gateway
            }
        }
    }

    /// Returns and clears the requested sidebar page, if any.
    func consumeRequestedPage() -> SettingsPage? {
        guard let page = requestedPage else { return nil }
        requestedPage = nil
        return page
    }

    /// Consumes the pair-phone request only when the Gateway pane can show the sheet.
    /// Leaves the flag set otherwise so a later pairable/ready status can retry.
    func consumePendingPairingPresentation(canPresent: Bool) -> Bool {
        guard pendingPairingPresentation, canPresent else { return false }
        pendingPairingPresentation = false
        return true
    }

    /// Reject collapsed or off-screen frames left by hosting layout or an
    /// earlier display configuration before making the window visible.
    private func restoreUsableFrame(_ window: NSWindow) {
        let screens = NSScreen.screens.map(\.visibleFrame)
        let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        window.contentMinSize = SettingsWindowGeometry.minimumContentSize(forVisibleFrame: screen)
        if SettingsWindowGeometry.needsReset(window.frame, screens: screens) {
            window.setContentSize(SettingsWindowGeometry.openingContentSize(forVisibleFrame: screen))
            window.center()
        }
    }
}

/// Manages the standalone update details window.
/// Update details open in their own window rather than as a sheet inside the
/// MenuBarExtra popover: sheets there detach, fight the popover for focus,
/// and pull it down along with themselves when dismissed.
@MainActor
final class UpdateWindowManager: ObservableObject {
    /// Shared for the same reason as `SettingsWindowManager.shared`: the
    /// observer in `VocaMacApp.init` opens this window too.
    static let shared = UpdateWindowManager()

    private var updateWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?

    /// The release currently on screen, so a newer one can replace it.
    private var presentedInfo: UpdateInfo?

    func open(appState: AppState, info: UpdateInfo) {
        // The App Store build is updated by the App Store; this window offers the DMG.
        guard AppDistribution.hasSelfUpdate else { return }
        if let window = updateWindow, window.isVisible {
            // Already showing this release — just bring it forward. If a
            // newer one arrived while the window was open, swap the contents
            // rather than leaving the stale release on screen.
            if presentedInfo != info {
                window.contentView = NSHostingView(rootView: detailView(appState: appState, info: info))
                presentedInfo = info
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let updateView = detailView(appState: appState, info: info)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 580),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "VocaMac Update"
        // The dawn scene runs up under a transparent title bar.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = VocaDesign.canvasNSColor
        window.contentView = NSHostingView(rootView: updateView)
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)

        self.updateWindow = window
        self.presentedInfo = info

        // Show in the Dock so the window can take focus.
        DockVisibilityCoordinator.shared.windowDidOpen()
        NSApp.activate(ignoringOtherApps: true)

        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateWindow = nil
                self.presentedInfo = nil
                if let observer = self.closeObserver {
                    NotificationCenter.default.removeObserver(observer)
                    self.closeObserver = nil
                }
                DockVisibilityCoordinator.shared.windowDidClose()
            }
        }
    }

    private func detailView(appState: AppState, info: UpdateInfo) -> some View {
        UpdateDetailView(info: info, isPresented: Binding(
            get: { true },
            set: { [weak self] stillPresented in
                if !stillPresented { self?.updateWindow?.close() }
            }
        ))
        .environmentObject(appState)
    }
}

/// Manages the onboarding window
@MainActor
final class OnboardingWindowManager: ObservableObject {
    /// Shared instance. Every caller lives in a closure created by
    /// `VocaMacApp.init`, where a `@StateObject` is not yet installed on a
    /// view: each access there builds a *new* manager that is released as soon
    /// as the call returns. A per-App-struct manager therefore forgets its own
    /// window the moment it is shown — nothing is left to bring an existing
    /// window forward, and the close observer token dies with it, so the Dock
    /// is never told the window went away.
    static let shared = OnboardingWindowManager()

    private var onboardingWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?

    private init() {}

    func open(appState: AppState) {
        // If window already exists, just bring it to front
        if let window = onboardingWindow, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // Create a new window
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        // Create the onboarding view. It closes this window directly rather
        // than going back through the manager, so "Finish" and "Set up later"
        // work regardless of who still holds a reference to the manager.
        let onboardingView = OnboardingView(initialStep: appState.onboardingStartStep) { [weak window] in
            window?.close()
        }
            .environmentObject(appState)

        window.contentMinSize = NSSize(width: 880, height: 600)
        window.title = "Welcome to VocaMac"
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: onboardingView)
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)

        self.onboardingWindow = window

        // Show in the Dock so the window can take focus.
        DockVisibilityCoordinator.shared.windowDidOpen()
        NSApp.activate(ignoringOtherApps: true)

        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onboardingWindow = nil
                if let observer = self.closeObserver {
                    NotificationCenter.default.removeObserver(observer)
                    self.closeObserver = nil
                }
                DockVisibilityCoordinator.shared.windowDidClose()
            }
        }
    }
}

struct VocaMacApp: App {
    /// Set by the first `init`; see the URL observer there.
    @MainActor private static var didInstallURLObserver = false
    @MainActor private static var didInstallUpdateObserver = false
    @NSApplicationDelegateAdaptor(VocaApplicationDelegate.self) private var applicationDelegate
    @StateObject private var appState = AppState.production()
    @StateObject private var settingsManager = SettingsWindowManager.shared
    @StateObject private var updateWindowManager = UpdateWindowManager.shared
    @StateObject private var fileTranscriptionManager = FileTranscriptionWindowManager.shared
    @StateObject private var scratchpadManager = ScratchpadWindowManager.shared
    @StateObject private var meetingCaptureManager = MeetingCaptureWindowManager()

    var body: some Scene {
        // Menu bar presence — the primary UI for VocaMac
        MenuBarExtra {
            MenuBarView(
                settingsManager: settingsManager,
                updateWindowManager: updateWindowManager,
                fileTranscriptionManager: fileTranscriptionManager,
                scratchpadManager: scratchpadManager,
                meetingCaptureManager: meetingCaptureManager
            )
                .environmentObject(appState)
        } label: {
            MenuBarIcon(
                appStatus: appState.appStatus,
                isCommandMode: appState.commandModeSession != nil,
                readiness: MenuBarReadiness(appState.dictationReadiness),
                accessibilityLabel: appState.menuBarAccessibilityLabel
            )
                .onAppear {
                    // Trigger startup from the SwiftUI lifecycle so it only runs
                    // on the AppState instance that SwiftUI actually retains.
                    // Previously, startup ran in AppState.init() which caused
                    // double initialization (and double event taps) because
                    // SwiftUI may instantiate the App struct more than once.
                    appState.triggerStartupIfNeeded()
                }
        }
        .menuBarExtraStyle(.window)
    }

    @MainActor init() {
        // Ensure only one instance of VocaMac is running
        Self.ensureSingleInstance()
        appState.repairLegacyOnboardingCompletionIfNeeded()

        // For .app bundles, Dock hiding is handled by LSUIElement=true in Info.plist.
        // For direct binary execution, we set it programmatically.
        DispatchQueue.main.async {
            NSApp?.setActivationPolicy(.accessory)
        }

        // Listen for setup requests from Settings. Reopening setup must not
        // clear the durable completion flag: closing a refresher window should
        // never make onboarding appear again after the next login.
        NotificationCenter.default.addObserver(
            forName: .showOnboarding,
            object: nil,
            queue: .main
        ) { [self] _ in
            Task { @MainActor [self] in
                OnboardingWindowManager.shared.open(appState: self.appState)
            }
        }

        // SwiftUI can build the App struct more than once. A second observer
        // would handle every link twice — two confirmations, and a toggle
        // link that starts and immediately stops recording.
        if !Self.didInstallURLObserver {
            Self.didInstallURLObserver = true
            NotificationCenter.default.addObserver(
                forName: .vocaOpenURL,
                object: nil,
                queue: .main
            ) { [self] notification in
                guard let url = notification.object as? URL,
                      let link = VocaDeepLink(url: url) else { return }
                let returnTarget: NSRunningApplication?
                if link.requiresExternalConfirmation {
                    // Registered on the main queue, so this is the main actor.
                    let (target, allowed) = MainActor.assumeIsolated {
                        let target = Self.deepLinkReturnTarget(
                            lastActive: self.appState.frontmostAppResolver.lastActiveApplication()
                        )
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = "Allow VocaMac action?"
                        alert.informativeText = "Another app or website asked VocaMac to \(link.confirmationDescription). Continue only if you initiated this action."
                        alert.addButton(withTitle: "Allow")
                        alert.addButton(withTitle: "Cancel")
                        return (target, alert.runModal() == .alertFirstButtonReturn)
                    }
                    returnTarget = target
                    guard allowed else { return }
                } else {
                    returnTarget = nil
                }
                Task { @MainActor [self] in
                    // The confirmation window activates VocaMac. Put the user's
                    // original destination back in front before recording or text
                    // insertion resolves its target.
                    var isBackInFront = false
                    if let returnTarget {
                        isBackInFront = await Self.reactivate(returnTarget)
                    }
                    if link == .pasteLast, !DeepLinkReturnTarget.shouldPaste(
                        returnTargetPID: isBackInFront ? returnTarget?.processIdentifier : nil,
                        frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                        ownPID: ProcessInfo.processInfo.processIdentifier
                    ) {
                        appState.showDeepLinkError(
                            "Couldn't return to the app you came from, so nothing was pasted. Use the Paste Last Dictation shortcut there instead."
                        )
                        return
                    }
                    await appState.handleDeepLink(link)
                    switch link {
                    case .history:
                        settingsManager.open(appState: appState)
                    case .settings:
                        // Open the Settings sheet, not whichever sidebar page
                        // the window last showed.
                        settingsManager.open(appState: appState, page: .dictation)
                    case .transcribeFile:
                        fileTranscriptionManager.open(appState: appState)
                    case .scratchpad:
                        scratchpadManager.open(appState: appState)
                    case .startDictation, .stopDictation, .toggleDictation, .pasteLast:
                        break
                    }
                }
            }
        }

        // Same guard against a second observer: SwiftUI can run `init` again.
        if !Self.didInstallUpdateObserver {
            Self.didInstallUpdateObserver = true
            NotificationCenter.default.addObserver(
                forName: .vocaShowUpdate,
                object: nil,
                queue: .main
            ) { [self] _ in
                Task { @MainActor [self] in
                    // The click may have started VocaMac, or come after "Later".
                    self.appState.updateChecker.restoreKnownUpdate()
                    guard let info = self.appState.updateChecker.activeUpdateInfo else { return }
                    UpdateWindowManager.shared.open(appState: self.appState, info: info)
                }
            }
        }

        // Show onboarding on first launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            if !self.appState.hasCompletedOnboarding {
                OnboardingWindowManager.shared.open(appState: self.appState)
            }
        }
    }

    /// The app a confirmed deep link should act on (#337). macOS brings
    /// VocaMac forward to deliver the URL, so the frontmost app is usually
    /// VocaMac by now; fall back to the last other app the user was in.
    /// The exact instance is kept, not looked up by bundle ID: with two
    /// copies of an app running, the first match may not be the user's.
    private static func deepLinkReturnTarget(lastActive: NSRunningApplication?) -> NSRunningApplication? {
        let frontmost = NSWorkspace.shared.frontmostApplication
        guard let bundleID = DeepLinkReturnTarget.bundleIdentifier(
            frontmost: frontmost?.bundleIdentifier,
            lastActive: lastActive?.bundleIdentifier,
            ownBundleIdentifier: Bundle.main.bundleIdentifier
        ) else { return nil }
        return frontmost?.bundleIdentifier == bundleID ? frontmost : lastActive
    }

    /// Put `app` back in front and wait (up to a second) until it is, so a
    /// paste or recording that follows targets it rather than VocaMac.
    /// False when it quit or didn't come forward, or lost focus again while
    /// it restored its window.
    @MainActor
    private static func reactivate(_ app: NSRunningApplication) async -> Bool {
        guard !app.isTerminated else { return false }
        NSApp.yieldActivation(to: app)
        app.activate()
        func isFront() -> Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
        }
        for _ in 0..<20 {
            if isFront() {
                // Let the app restore its key window and focused field.
                try? await Task.sleep(for: .milliseconds(100))
                if isFront() { return true }
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        VocaLogger.warning(.general, "Could not bring \(app.localizedName ?? "the previous app") back in front after a deep link")
        return false
    }

    /// Terminate any other running instances of VocaMac
    private static func ensureSingleInstance() {
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.vocamac.app")

        for app in runningApps where app.processIdentifier != currentPID {
            VocaLogger.info(.general, "Terminating previous instance (PID \(app.processIdentifier))")
            app.terminate()
        }

        // Not in the App Store build: it always runs from its bundle, and the
        // sandbox can't start `ps`.
#if !APP_STORE
        // Also kill by process name for direct binary execution (no bundle ID).
        // Match the executable's own name, never a substring of the command
        // line: `tail -f ~/Library/Logs/VocaMac/…`, an editor with
        // `Sources/VocaMac/…` open, or `xcodebuild -scheme VocaMac` must not
        // be terminated. A running headless CLI job (e.g.
        // `VocaMac --transcribe-file ... --json`) is left alone too.
        //
        // Off the main thread: spawning `ps` and reading every process's
        // command line held up launch, and the bundled app's instances are
        // already ended above.
        let quittingPIDs = Set(runningApps.map(\.processIdentifier)).subtracting([currentPID])
        DispatchQueue.global(qos: .utility).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/ps")
            task.arguments = ["-axo", "pid=,ucomm=,args="]

            let pipe = Pipe()
            task.standardOutput = pipe

            do {
                try task.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                if let output = String(data: data, encoding: .utf8) {
                    let previous = previousGUIInstancePIDs(psOutput: output, currentPID: currentPID)
                    // An instance asked to quit above saves its data and stops
                    // its gateway first; SIGTERM would cut that short. It is
                    // sent only to one that still hasn't quit.
                    let deadline = Date().addingTimeInterval(quitGraceSeconds)
                    while quittingPIDs.contains(where: { kill($0, 0) == 0 }), Date() < deadline {
                        usleep(100_000)
                    }
                    for pid in previous where !quittingPIDs.contains(pid) || kill(pid, 0) == 0 {
                        VocaLogger.info(.general, "Killing previous VocaMac process (PID \(pid))")
                        kill(pid, SIGTERM)
                    }
                }
            } catch {
                // ps not found or failed — not critical
            }
        }
#endif
    }

    /// How long a previous instance may take to quit on its own: the gateway
    /// alone can take 4.5 seconds (`GatewayEmbedController.stopForTermination`).
    private nonisolated static let quitGraceSeconds: TimeInterval = 8

    /// PIDs of other GUI VocaMac processes in `ps -axo pid=,ucomm=,args=`
    /// output: the executable name must be exactly `VocaMac`, and headless CLI
    /// invocations (see `CLICommand.cliFlags`) are skipped.
    nonisolated static func previousGUIInstancePIDs(psOutput: String, currentPID: Int32) -> [Int32] {
        psOutput.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count >= 2, let pid = Int32(fields[0]), pid != currentPID,
                  fields[1] == "VocaMac" else { return nil }
            let arguments = fields.count > 2 ? fields[2].split(separator: " ").map(String.init) : []
            guard !arguments.contains(where: CLICommand.cliFlags.contains) else { return nil }
            return pid
        }
    }
}

// MARK: - Menu Bar Icon

/// Renders the Voca mark in the menu bar with color changes based on app status.
///
/// Idle uses a template SF Symbol mic so it matches neighboring status items.
/// Recording tints the Voca mark brand green. Processing and error keep SF Symbols.
///
/// MenuBarExtra strips SwiftUI `.foregroundStyle()` colors, so status colors
/// are applied via `NSImage` + `sourceAtop` with `isTemplate = false`.
///
/// States:
///   • idle       → SF Symbol mic.fill (template, adapts to menu bar);
///                  dimmed, with a badge when a permission or model is missing
///                  (still template)
///   • recording  → Voca mark in brand green (mic hot)
///   • processing → yellow ellipsis (non-template, colored)
///   • error      → orange warning (non-template, colored)
struct MenuBarIcon: View {
    let appStatus: AppStatus
    var isCommandMode = false
    var readiness: MenuBarReadiness = .ready
    /// Says what the app is doing or needs ("VocaMac, recording").
    var accessibilityLabel = "VocaMac"

    var body: some View {
        Image(nsImage: makeMenuBarIcon())
            .accessibilityLabel(accessibilityLabel)
    }

    private func makeMenuBarIcon() -> NSImage {
        let image = makeStatusImage()
        // The status item reads the image's description too.
        image.accessibilityDescription = accessibilityLabel
        return image
    }

    private func makeStatusImage() -> NSImage {
        switch MenuBarIconStyle.style(for: appStatus, isCommandMode: isCommandMode, readiness: readiness) {
        case .systemSymbolTemplate(let name):
            return fallbackSymbol(named: name, tint: nil)
        case .notReadyTemplate(let badged):
            return notReadySymbol(badged: badged)
        case .brandMarkTinted:
            if let mark = sizedMark() {
                return tintedImage(base: mark, color: BrandAssets.brandColor)
            }
            return fallbackSymbol(named: "mic.fill", tint: BrandAssets.brandColor)
        case .systemSymbol(let name):
            return fallbackSymbol(named: name, tint: statusColor)
        }
    }

    /// Point size of the SF Symbols in the menu bar slot.
    private static let symbolPointSize: CGFloat = 16

    /// Menu-bar point size for the brand mark.
    /// Slightly above the 16pt SF Symbol default so the line-art mic reads at a
    /// similar visual weight to neighboring status items.
    private static let markPointSize: CGFloat = 20

    /// Sized copy of the bundled mic mark, or `nil` if the asset is missing.
    ///
    /// The mark is taller than it is wide, so it is scaled to fit the square
    /// slot (not stretched) and centered — that uses the full slot height.
    private func sizedMark() -> NSImage? {
        guard let mark = BrandAssets.mark else { return nil }
        let slot = Self.markPointSize
        let size = NSSize(width: slot, height: slot)
        return NSImage(size: size, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            let markSize = mark.size
            guard markSize.width > 0, markSize.height > 0 else { return false }
            let scale = min(rect.width / markSize.width, rect.height / markSize.height)
            let drawSize = NSSize(width: markSize.width * scale, height: markSize.height * scale)
            let drawRect = NSRect(
                x: rect.midX - drawSize.width / 2,
                y: rect.midY - drawSize.height / 2,
                width: drawSize.width,
                height: drawSize.height
            )
            mark.draw(in: drawRect)
            return true
        }
    }

    private func fallbackSymbol(named name: String, tint: NSColor?) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: Self.symbolPointSize, weight: .regular)
        guard let baseImage = NSImage(systemSymbolName: name, accessibilityDescription: "VocaMac")?
            .withSymbolConfiguration(config) else {
            return NSImage(systemSymbolName: "mic", accessibilityDescription: "VocaMac") ?? NSImage()
        }

        guard let tint else {
            let copy = baseImage.copy() as? NSImage ?? baseImage
            copy.isTemplate = true
            return copy
        }

        return tintedImage(base: baseImage, color: tint)
    }

    /// The mic at reduced opacity, with a solid dot in its corner when the
    /// user has something to fix. A template image renders by alpha alone, so
    /// both stay legible on light and dark menu bars.
    private func notReadySymbol(badged: Bool) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: Self.symbolPointSize, weight: .regular)
        guard let mic = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else {
            return fallbackSymbol(named: "mic", tint: nil)
        }
        let image = NSImage(size: mic.size, flipped: false) { rect in
            mic.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.4)
            guard badged else { return true }
            let diameter = max(5, rect.width * 0.42)
            let dot = NSRect(x: rect.maxX - diameter, y: rect.minY, width: diameter, height: diameter)
            // A clear ring keeps the dot apart from the mic under it.
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    private func tintedImage(base: NSImage, color: NSColor) -> NSImage {
        let size = base.size
        let tinted = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.isTemplate = false
        return tinted
    }

    private var statusColor: NSColor {
        if isCommandMode { return VocaDesign.commandNSColor }
        switch appStatus {
        case .idle:       return BrandAssets.brandColor
        case .recording:  return BrandAssets.brandColor
        case .processing: return .systemYellow
        case .error:      return .systemOrange
        }
    }
}
