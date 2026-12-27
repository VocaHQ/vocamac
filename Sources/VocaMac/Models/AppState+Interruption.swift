// AppState+Interruption.swift
// VocaMac
//
// Keeps what was said when something other than the user ends a dictation.

import Foundation

/// What ended a dictation, when it wasn't the user.
enum DictationInterruption {
    case microphoneLost
    /// An app on the "Pause for apps" list opened.
    case pausedForApp
}

extension AppState {
    /// Whether a recording cut short can be transcribed like one the user
    /// stopped. Not one whose microphone is still opening, and not a Command
    /// Mode edit: half an instruction must not rewrite the selection.
    var canDeliverUnfinishedDictation: Bool {
        isRecording && !isStartingAudio && !isStoppingAudio && commandModeSession == nil
    }

    /// Handle the microphone changing under VocaMac, unless a recording is
    /// left that has to be reset.
    func handledDeviceChange() async -> Bool {
        if handledDeviceChangeWithoutRecovery() { return true }
        return await deliveredInterruptedDictation()
    }

    /// The microphone went away mid-dictation. The audio engine still holds
    /// what it heard, so transcribe that and say why the recording ended;
    /// it used to be dropped without a word. False when there is nothing to
    /// deliver, and the caller resets the recording.
    func deliveredInterruptedDictation() async -> Bool {
        guard canDeliverUnfinishedDictation else { return false }
        VocaLogger.warning(.appState, "The microphone was disconnected — transcribing what was said until then")
        inputDeviceFallbackNotice = "The microphone was disconnected, so your dictation ended early."
        await stopRecordingAndTranscribe(endsHotKeyToggle: true, cutShort: .microphoneLost)
        return true
    }

    /// Keep text that must not be typed in the menu bar: another app is in
    /// front now, or an app pause cut the dictation short. Then the app that
    /// just opened may have taken the keyboard, and it isn't the one the
    /// user was dictating into.
    func holdUndelivered(_ text: String, pausedForApp: Bool) {
        // A lone "um" leaves nothing to keep, and mustn't replace text
        // already waiting.
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            cursorOverlay.hide()
            appStatus = .idle
            return
        }
        heldOutput = text
        let reason = pausedForApp ? "Dictation paused." : "The app changed."
        showOverlayFailure("\(reason) Your text is saved in the menu bar.")
        cursorOverlay.hide()
        // The held text stays in the menu bar; the error itself clears so
        // the app doesn't stay in .error.
        let detail = pausedForApp ? autoPausedMessage : "The destination app changed."
        showTemporaryError("\(detail) Your dictation is saved in the menu bar; copy it to paste where you want.")
    }

    /// Whether the shortcut still works while another app has secure
    /// keyboard entry on.
    var hotKeyWorksUnderSecureInput: Bool {
        CarbonHotKeyRegistry.isRegistrable(HotKeyCombo(keyCode: hotKeyCode, modifiers: hotKeyModifiers))
    }
}
