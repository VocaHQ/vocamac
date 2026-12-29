// AppState+Updates.swift
// VocaMac
//
// Looking for new versions at launch and while VocaMac keeps running.

import Foundation

extension AppState {
    /// Show an update found earlier, check now if one is due, and keep
    /// checking: a menu bar app can stay open for weeks.
    func startUpdateChecks() async {
        guard !skipSystemIntegration else { return }
        updateChecker.notifier = UpdateNotifier.shared
        updateChecker.startPeriodicChecks()
        await updateChecker.checkOnLaunchIfNeeded()
    }
}
