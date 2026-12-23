import AppKit

/// The name and destination of the system permission used for cross-app dictation.
enum AccessibilityPrivacySettings {
    case accessibility
    case deviceControl
    case protectionOverride

    static var current: Self {
        Self(version: ProcessInfo.processInfo.operatingSystemVersion)
    }

    init(version: OperatingSystemVersion) {
        switch (version.majorVersion, version.minorVersion) {
        case (0..<27, _): self = .accessibility
        case (27, 0..<3): self = .deviceControl
        default: self = .protectionOverride
        }
    }

    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .deviceControl: return "Device Control and Data Access"
        case .protectionOverride: return "System & App Protection Override"
        }
    }

    var setupInstructions: String? {
        guard self == .protectionOverride else { return nil }
        return "In System Settings → Privacy & Security → \(title), check for VocaMac. "
            + "If it’s missing, click + and select VocaMac under Recently Requested or use Choose App. "
            + "When macOS asks, choose to override (or bypass) system protections, not Choose Apps. "
            + "If its access is already enabled, quit and reopen VocaMac."
    }

    var settingsURL: URL? {
        let pane = self == .accessibility
            ? "com.apple.preference.security"
            : "com.apple.settings.PrivacySecurity.extension"
        // On 27.3, the original anchor opens the override list. Apple uses a
        // separate Privacy_AccessibilityApps anchor for designated assistive apps.
        return URL(string: "x-apple.systempreferences:\(pane)?Privacy_Accessibility")
    }

    @MainActor
    func openSettings() {
        if let settingsURL, NSWorkspace.shared.open(settingsURL) { return }
        if let privacyURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") {
            NSWorkspace.shared.open(privacyURL)
        }
    }
}
