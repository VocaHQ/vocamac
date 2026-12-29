// MockUpdateNotifier.swift
// VocaMac
//
// Records update notifications instead of showing them.

@testable import VocaMac

@MainActor
final class MockUpdateNotifier: UpdateNotifying {
    var accepts = true
    /// Runs while macOS would be asking for permission.
    var whileAsking: () -> Void = {}
    private(set) var notified: [String] = []
    private(set) var clearCount = 0

    func notify(_ info: UpdateInfo, ifStill isCurrent: @MainActor () -> Bool) async -> Bool {
        whileAsking()
        guard isCurrent() else { return false }
        notified.append(info.version)
        return accepts
    }

    func clear() { clearCount += 1 }
}
