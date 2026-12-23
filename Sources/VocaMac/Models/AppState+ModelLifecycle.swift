// AppState+ModelLifecycle.swift
// VocaMac
//
// Model loading and unloading, and keeping the cleanup model warm. Moved out of AppState.swift unchanged.

import Foundation
import SwiftUI
import Combine
import AppKit
import os

extension AppState {

    // MARK: - Model Management

    /// - Parameter persistsSelection: False only for a stand-in loaded because
    ///   the chosen model isn't available; the saved choice is left alone.
    func loadModel(_ size: ModelSize? = nil, persistsSelection: Bool = true) async {
        _ = try? await modelOperationSerializer.run { [self] in
            await performLoadModel(size, persistsSelection: persistsSelection)
        }
    }

    /// Perform one model load after earlier model operations have completed.
    func performLoadModel(_ size: ModelSize? = nil, persistsSelection: Bool = true) async {
        loadGeneration += 1
        let generation = loadGeneration

        let previousLoadedModelName = transcriber.loadedModelName
        let previousModelSize = currentModel?.size
            ?? previousLoadedModelName.flatMap { modelManager.modelSize(from: $0) }
            ?? ModelSize(rawValue: selectedModelSize)
        let hadLoadedModel = transcriber.isModelLoaded

        // Decide the model here rather than passing nil and letting WhisperKit
        // auto-select. Its choice arrives with no progress reporting and lands
        // in its own cache, and it is only a WhisperKit choice, so it can
        // never reach the other three engines. Resolving first means the
        // download and memory paths below always know what they are handling.
        guard let targetSize = size ?? resolvedDefaultModel() else {
            let failureMessage = "No speech model is available for this Mac."
            showTemporaryError(failureMessage)
            VocaLogger.error(.appState, failureMessage)
            clearActiveModelState()
            return
        }
        let modelName = modelManager.modelIdentifier(for: targetSize)

        // Refuse known-too-large loads before WhisperKit/CoreML can hang the
        // UI spinner under memory pressure (vocamac#250). Leave any already
        // loaded model alone — we never started a load, so do not restore/clear.
        //
        // The resident model is still in memory at this point: the router only
        // unloads it once the load is under way. Credit what it will release,
        // or switching away from a large engine (Parakeet especially) is
        // measured against memory that model is about to give back.
        let reclaimableGB = hadLoadedModel ? (previousModelSize?.ramRequiredGB ?? 0) : 0
        if !modelFitsInMemory(targetSize, reclaimableGB) {
            let isFirstLoad = !CompiledModelRecord().hasLoaded(targetSize)
            let needed = String(
                format: "%.1f",
                isFirstLoad ? targetSize.firstLoadRAMRequiredGB : targetSize.ramRequiredGB
            )
            let failureMessage =
                "Not enough free memory to load \(targetSize.displayName) "
                + "(~\(needed) GB needed). Free RAM or choose a smaller model."
            showTemporaryError(failureMessage)
            VocaLogger.error(.appState, failureMessage)
            return
        }

        // Fetch the weights ourselves when they are missing, so the wait shows
        // real download progress. Left to the engine it is a silent multi-GB
        // transfer behind a spinner that only ever says "Loading model…" —
        // and for WhisperKit the files land in its own cache rather than ours.
        // Settings' "Download & Load" already does this; every other entry
        // point (a hotkey reloading after the files were deleted, a language
        // change, an intent) arrives here instead.
        //
        // Downloads run outside `modelOperationSerializer`, so this cannot
        // deadlock behind itself; it joins a download of the same model that
        // Settings already started.
        if !modelManager.isModelDownloaded(targetSize) {
            VocaLogger.info(
                .appState,
                "\(targetSize.displayName) is not downloaded — fetching it before loading"
            )
            // A bundled copy costs a file move instead of a transfer.
            if await installBundledOrFallback(preferred: targetSize) {
                refreshModelStatuses()
            }
            if !modelManager.isModelDownloaded(targetSize) {
                await performDownloadModel(targetSize)
            }
            guard generation == loadGeneration else {
                clearLoadingFlag(for: targetSize)
                return
            }
            guard modelManager.isModelDownloaded(targetSize) else {
                // The download path owns its own messaging, including staying
                // quiet when the user cancelled, so do not invent one here.
                clearLoadingFlag(for: targetSize)
                return
            }
        }

        // A listed app opened, perhaps while the files downloaded: keep the
        // choice and leave the load for when the pause ends.
        if isAutoPaused {
            VocaLogger.info(.appState, "Paused for an app: \(targetSize.displayName) loads when it quits")
            if persistsSelection { selectedModelSize = targetSize.rawValue }
            clearLoadingFlag(for: targetSize)
            return
        }

        // Mark the model as loading in the UI
        if let idx = availableModels.firstIndex(where: { $0.size == targetSize }) {
            availableModels[idx].isLoading = true
            availableModels[idx].loadingStatus = "Preparing…"
        }

        do {
            // The files are present by now, so the engine loads from our own
            // cache instead of fetching its own copy. WhisperKit handles
            // tokenizer fetching itself — we don't pre-validate those files.
            let folderURL = modelManager.modelFolder(for: targetSize)
            let isFirstLoad = !CompiledModelRecord().hasLoaded(targetSize)
            if isFirstLoad && targetSize.engine.compilesForNeuralEngine {
                VocaLogger.info(
                    .appState,
                    "First load of \(targetSize.displayName) on this macOS build: compiling for the Neural Engine"
                )
            }

            // Update status: unpacking
            if let idx = availableModels.firstIndex(where: { $0.size == targetSize }) {
                availableModels[idx].loadingStatus = targetSize.loadingStatus(
                    forPhase: "Unpacking model…", isFirstLoad: isFirstLoad
                )
            }

            // Load model with status callback. Kept as a task of its own so
            // Force Recovery can give up on a load that never returns.
            let onPhaseChange: @Sendable (String) -> Void = { [weak self] phase in
                Task { @MainActor in
                    guard let self = self else { return }
                    if let idx = self.availableModels.firstIndex(where: { $0.size == targetSize }) {
                        self.availableModels[idx].loadingStatus = targetSize.loadingStatus(
                            forPhase: phase, isFirstLoad: isFirstLoad
                        )
                    }
                }
            }
            let speech = transcriber
            let loadLanguageKey = languageChangeKey
            let load = Task { try await speech.loadModel(name: modelName, folder: folderURL, onPhaseChange: onPhaseChange) }
            inFlightModelLoad = load
            defer { if inFlightModelLoad == load { inFlightModelLoad = nil } }
            try await withTaskCancellationHandler {
                try await load.value
            } onCancel: {
                load.cancel()
            }
            // CoreML has cached the compile even if a newer load supersedes
            // this one, so record it before any early return.
            CompiledModelRecord().recordLoad(targetSize)
            loadedLanguageKey = loadLanguageKey

            // A newer loadModel started while we were waiting; leave UI to it.
            guard generation == loadGeneration else {
                clearLoadingFlag(for: targetSize)
                return
            }

            // Persist the resolved model as the user's preference
            if persistsSelection {
                selectedModelSize = targetSize.rawValue
                startupModelStandIn = nil
            }

            // The outgoing model was in use until now.
            stampModelsInUse()
            // Update model states — clear all, then mark the loaded one as active
            for i in availableModels.indices {
                let matches = availableModels[i].size == targetSize
                availableModels[i].isActive = matches
                availableModels[i].isLoading = false
                availableModels[i].loadingStatus = "Loading…"
                if matches {
                    availableModels[i].isDownloaded = modelManager.isModelDownloaded(targetSize)
                    currentModel = availableModels[i]
                }
            }

            stampModelsInUse()
            lastModelUnloadReason = nil
            processMemoryBeforeUnloadMB = nil
            processMemoryAfterUnloadMB = nil
            VocaLogger.info(.appState, "Model ready: \(targetSize.displayName)")
            downloadVocabularyBoostIfUseful()
            restartIdleUnloadTimer()
        } catch {
            // A newer load superseded this one; do not restore over it.
            guard generation == loadGeneration else {
                clearLoadingFlag(for: targetSize)
                return
            }

            for i in availableModels.indices {
                availableModels[i].isLoading = false
                availableModels[i].loadingStatus = "Loading…"
            }

            let failureMessage = "Failed to load \(targetSize.displayName): \(error.localizedDescription)"
            showTemporaryError(failureMessage)
            VocaLogger.error(.appState, failureMessage)

            await restorePreviousModelIfNeeded(
                afterFailedLoadFor: targetSize,
                previousSize: previousModelSize,
                previousName: previousLoadedModelName,
                hadLoadedModel: hadLoadedModel,
                originalFailureMessage: failureMessage
            )
        }
    }

    /// Synchronize AppState's model metadata after a successful load.
    func markModelActive(_ size: ModelSize) {
        currentModel = nil
        for i in availableModels.indices {
            let matches = availableModels[i].size == size
            availableModels[i].isActive = matches
            availableModels[i].isLoading = false
            availableModels[i].loadingStatus = "Loading…"
            if matches {
                availableModels[i].isDownloaded = modelManager.isModelDownloaded(size)
                currentModel = availableModels[i]
            }
        }
    }

    /// Clear the loading spinner on a superseded load without touching others.
    private func clearLoadingFlag(for size: ModelSize?) {
        guard let size,
              let idx = availableModels.firstIndex(where: { $0.size == size }) else {
            return
        }
        availableModels[idx].isLoading = false
        availableModels[idx].loadingStatus = "Loading…"
    }

    /// Reload the active model when "Transcribe as you speak" no longer
    /// matches the loaded encoder (a Unified checkpoint's streaming export is
    /// a different model).
    ///
    /// After a settings import, which writes `selectedModelSize` directly.
    ///
    /// Without this the old model kept decoding while recording choices read
    /// the imported one, and the switch happened silently at the next idle
    /// reload, downloading first if needed. Now the imported model loads at
    /// once with the usual progress. One this Mac can't run (Apple Speech
    /// before macOS 26, say) is not kept: the loaded model stays chosen, or
    /// the same fallback launch uses. When the model doesn't change, an
    /// imported "Transcribe as you speak" is applied to it.
    ///
    /// The choice is read now but acted on once earlier model work finishes:
    /// a load already running saves its own model as the choice when it ends.
    func applyImportedSpeechModel() async {
        let importedChoice = selectedModelSize
        _ = try? await modelOperationSerializer.run { @MainActor [self] in
            let usable = adoptImportedSpeechChoice(importedChoice)
            // The load waits for the pause to end, and reads the choice then.
            guard !isAutoPaused else { return }
            guard let loaded = currentModel?.size, loaded != usable else {
                // Nothing loaded: the next dictation loads the choice. Same
                // model: only the streaming encoder may need to change.
                if let size = liveStreamingReloadTarget() {
                    await performLoadModel(size)
                }
                return
            }
            VocaLogger.info(.appState, "Settings import chose \(usable.displayName) — loading it")
            await performLoadModel(usable)
            // A failed switch (memory, download, load) leaves the old model
            // loaded; the choice must name it, or recording choices would
            // follow an engine that isn't decoding.
            // During a pause the choice stands and loads when the pause ends.
            if !isAutoPaused, let stillLoaded = currentModel?.size, stillLoaded != usable {
                VocaLogger.warning(.appState, "Couldn't switch to the imported \(usable.displayName); keeping \(stillLoaded.displayName)")
                selectedModelSize = stillLoaded.rawValue
            }
        }
    }

    /// Save the imported speech model as the choice, or what replaces one
    /// this Mac can't run.
    private func adoptImportedSpeechChoice(_ importedChoice: String) -> ModelSize {
        let imported = ModelSize(rawValue: importedChoice)
        let usable = imported.flatMap { modelManager.isModelSupported($0) ? $0 : nil }
            ?? currentModel?.size
            ?? startupFallbackModel(for: imported ?? .tiny)
        if usable.rawValue != importedChoice {
            VocaLogger.warning(
                .appState,
                "Imported speech model \(importedChoice) can't run on this Mac; keeping \(usable.displayName)"
            )
        }
        selectedModelSize = usable.rawValue
        return usable
    }

    /// Queued behind any model operation in progress and decided only once it
    /// has finished: a change made while a load is under way is compared
    /// with what that load actually produced, so it is never dropped.
    func reloadModelForLiveStreamingChangeIfNeeded() async {
        _ = try? await modelOperationSerializer.run { @MainActor [self] in
            guard let size = liveStreamingReloadTarget() else { return }
            VocaLogger.info(.appState, "Transcribe as you speak changed — reloading \(size.displayName)")
            await performLoadModel(size)
        }
    }

    /// The loaded model, when its encoder disagrees with the setting.
    ///
    /// Nil when the chosen model is not the loaded one (an imported backup
    /// can pick another): reloading the old model would save it over that
    /// choice, and the next load applies the setting anyway.
    func liveStreamingReloadTarget() -> ModelSize? {
        guard let size = currentModel?.size,
              ModelSize(rawValue: selectedModelSize) == size,
              size.transcribesWhileSpeaking,
              transcriber.isModelLoaded,
              transcriber.isLiveStreamingLoaded != parakeetLiveStreaming else {
            return nil
        }
        return size
    }

    /// Reload the active model when the transcription language changes and
    /// the engine bakes that language into the loaded model (sherpa-onnx,
    /// Nemotron Unified, SenseVoice on the Neural Engine). Other engines
    /// take the language per transcription and need no reload.
    ///
    /// Decided once earlier model work finishes, as for "Transcribe as you
    /// speak": a load already under way has read the old language, and one
    /// that began after the change needs no second load.
    func reloadModelForLanguageChangeIfNeeded() async {
        _ = try? await modelOperationSerializer.run { @MainActor [self] in
            guard let size = currentModel?.size,
                  size.bindsLanguageAtLoadTime,
                  transcriber.isModelLoaded, !isAutoPaused,
                  loadedLanguageKey != languageChangeKey else {
                return
            }
            VocaLogger.info(.appState, "Language changed to \(selectedLanguage) — reloading \(size.displayName)")
            await performLoadModel(size)
        }
    }

    /// Put imported model settings into use now rather than at the next idle
    /// reload: the speech model, its language, the cleanup and Command Mode
    /// models, and the idle timeout.
    func applyImportedModelSettings() async {
        restartIdleUnloadTimer()
        await applyImportedSpeechModel()
        // Always, so a later switch back to the old language counts as a
        // change. A model already loaded with this one isn't loaded again.
        await languageDidChange()
        await syncCleanupAfterCommandEdit()
    }

    /// `syncTranscriptCleanup`, once a Command Mode edit that may be running
    /// on cleanup's model has finished (`finishCommandModelUse`).
    func syncCleanupAfterCommandEdit() async {
        guard activeCommandEngine == nil else {
            cleanupSyncAfterCommand = true
            return
        }
        await syncTranscriptCleanup()
    }

    /// What a language change is judged by: the recognition language, and
    /// the language a model that binds it at load would be given.
    var languageChangeKey: String {
        let pinned = selectedLanguage == TranscriptionLanguage.auto.code ? nil : selectedLanguage
        let loadLanguage = TranscriptionRouter.loadLanguage(selected: pinned, spoken: spokenLanguages)
        return "\(selectedLanguage)|\(loadLanguage ?? TranscriptionLanguage.auto.code)"
    }

    // MARK: Cleanup warm-up

    /// The options a dictation into `profile` is processed with.
    func dictationOptions(
        profile: WritingProfile, language: String?, contextTerms: [String], preview: Bool = false
    ) -> DictationOutputOptions {
        DictationOutputOptions(
            profile: profile, snippetList: snippets,
            cleanupEnabled: transcriptCleanupEnabled, rewritingEnabled: writingRewriteEnabled,
            model: selectedCleanupModelKind, customPrompt: effectiveCleanupPrompt,
            cleanupLevel: transcriptCleanupLevel, language: language, spokenLanguages: spokenLanguages,
            autoCapitalize: autoCapitalize, trailingSpace: appendTrailingSpace,
            preview: preview,
            dictionary: dictionaryContext(contextTerms: contextTerms, language: language),
            numbers: numberWriting, numberSymbols: numberSymbols,
            spokenEmoji: spokenEmoji, skipWhenClean: skipCleanDictations,
            repairsPauseStops: repairsPauseStops
        )
    }

    /// Whether sentences split at a thinking pause are joined
    /// (`FalseStopRepair`). A hidden default, on unless
    /// `defaults write com.vocamac.app vocamac.formatting.pauseStopRepair -bool NO`
    /// turns it off: a way back if the repair misjudges someone's speech.
    var repairsPauseStops: Bool {
        UserDefaults.standard.object(forKey: "vocamac.formatting.pauseStopRepair") as? Bool ?? true
    }

    /// Load the cleanup model and have it read the prompt the next dictation
    /// into `target` will use.
    ///
    /// llama.cpp keeps the tokens of its last request and reads only what is
    /// new. The cleanup prompt is about a thousand tokens and comes first, so
    /// once it has been read a dictation costs only its own words — but after
    /// a load, a Command Mode edit, or a switch between a prose app and a
    /// terminal, the next dictation used to read all of it while the user
    /// waited. This reads it ahead: at launch, after an edit, and when a
    /// recording starts, while the user is still speaking.
    func warmCleanupModel(
        for target: RunningAppSnapshot? = nil, codingAgentTerminal: RunningAppSnapshot? = nil
    ) async {
        guard cleanupUsesLocalModel, !isAutoPaused else { return }
        let target = target ?? frontmostAppResolver.styleTargetApp()
        let profile = nextWritingProfile
            ?? resolveWritingStyle(for: target, codingAgentTerminal: codingAgentTerminal).profile
        let language = selectedLanguage == "auto" ? nil : selectedLanguage
        await outputPipeline.warmUp(
            options: dictationOptions(profile: profile, language: language, contextTerms: [])
        )
    }

    /// Start a dictation that runs until the shortcut is pressed again (or
    /// silence ends it), whatever the activation mode is.
    func toggleHandsFreeDictation() async {
        if isCapturingAudio {
            await stopRecordingAndTranscribe()
            return
        }
        isHandsFreeSession = true
        await startRecording()
        if !isRecording {
            isHandsFreeSession = false
        }
    }

    /// Type the most recent dictation again at the cursor.
    func pasteLastDictation() {
        guard !isRecording, appStatus != .recording else { return }
        guard let text = lastDictationText else {
            showTemporaryError("There's no dictation to paste yet.")
            return
        }
        VocaLogger.info(.appState, "Pasting the last dictation again (\(text.count) chars)")
        textInjector.inject(text: text, preserveClipboard: preserveClipboard)
    }

    /// Something the menu's Cancel can stop: a recording, or a dictation
    /// still being transcribed or cleaned up.
    var canCancelDictation: Bool { isCapturingAudio || isTranscribing || isLoadingModelForRecording }

    func refreshCancelKeyArming(status: AppStatus? = nil) {
        guard let monitor = hotKeyManager as? HotKeyShortcutMonitoring else { return }
        let current = status ?? appStatus
        // A result on screen is closed with Escape whatever the dictation
        // setting says: it is the only key the panel has.
        monitor.setCancelKeyArmed(
            (escapeCancelsDictation && (current == .recording || isTranscribing || isLoadingModelForRecording))
                || commandReview != nil
        )
    }
}
