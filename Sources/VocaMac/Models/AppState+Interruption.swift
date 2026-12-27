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
        inputDeviceFallbackNotice = Self.microphoneLostNotice
        await stopRecordingAndTranscribe(endsHotKeyToggle: true, cutShort: .microphoneLost)
        return true
    }

    private static let microphoneLostNotice = "The microphone was disconnected, so your dictation ended early."

    /// Finish a dictation whose key came up, or whose microphone went away,
    /// before it could start.
    func finishEarlyRecording(
        keepingFirst: Int?, heldAudio: Task<[Float], Never>? = nil, cutShort: DictationInterruption?
    ) async {
        if cutShort == .microphoneLost { inputDeviceFallbackNotice = Self.microphoneLostNotice }
        await stopRecordingAndTranscribe(
            endsHotKeyToggle: true, keepingFirst: keepingFirst, heldAudio: heldAudio, cutShort: cutShort
        )
    }

    /// Whether a dictation may go into the app, given what ended it. Not
    /// after an app pause, and not several lines into a terminal or coding
    /// tool when the user didn't end it: typed or pasted, a line break there
    /// can run half a command.
    static func canDeliver(_ text: String, cutShort: DictationInterruption?, toCommandLine: Bool) -> Bool {
        switch cutShort {
        case nil: return true
        case .pausedForApp: return false
        case .microphoneLost: return !(toCommandLine && text.contains(where: \.isNewline))
        }
    }

    /// Keep text that must not be typed in the menu bar: another app is in
    /// front now, or `canDeliver` refused. After an app pause the app that
    /// just opened may have taken the keyboard, and it isn't the one the
    /// user was dictating into.
    func holdUndelivered(_ text: String, cutShort: DictationInterruption?) {
        // A lone "um" leaves nothing to keep, and mustn't replace text
        // already waiting.
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            cursorOverlay.hide()
            appStatus = .idle
            return
        }
        heldOutput = text
        let (reason, detail): (String, String)
        switch cutShort {
        case .pausedForApp: (reason, detail) = ("Dictation paused.", "An app on your pause list opened.")
        case .microphoneLost: (reason, detail) = ("Microphone lost.", "The microphone was disconnected.")
        case nil: (reason, detail) = ("The app changed.", "The destination app changed.")
        }
        showOverlayFailure("\(reason) Your text is saved in the menu bar.")
        cursorOverlay.hide()
        // The held text stays in the menu bar; the error itself clears so
        // the app doesn't stay in .error.
        showTemporaryError("\(detail) Your dictation is saved in the menu bar; copy it to paste where you want.")
    }

    /// Whether the shortcut still works while another app has secure
    /// keyboard entry on.
    var hotKeyWorksUnderSecureInput: Bool {
        CarbonHotKeyRegistry.isRegistrable(HotKeyCombo(keyCode: hotKeyCode, modifiers: hotKeyModifiers))
    }
}
