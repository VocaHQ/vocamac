// AppState+Interruption.swift
// VocaMac
//
// Keeps what was said when something other than the user ends a dictation.

import Foundation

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
        inputDeviceFallbackNotice = "The microphone was disconnected. VocaMac typed what you said until then."
        await stopRecordingAndTranscribe()
        return true
    }

    /// Whether the shortcut still works while another app has secure
    /// keyboard entry on.
    var hotKeyWorksUnderSecureInput: Bool {
        CarbonHotKeyRegistry.isRegistrable(HotKeyCombo(keyCode: hotKeyCode, modifiers: hotKeyModifiers))
    }
}
