// AppStateHistoryTests.swift
// VocaMac
//
// History, paste-last, cancel, retry, hands-free, and dictionary wiring.

import XCTest
@testable import VocaMac

@MainActor
final class AppStateHistoryTests: XCTestCase {

    private let speech = [Float](repeating: 0.2, count: 8_000)

    private func dictate(_ appState: AppState, _ mocks: TestMocks, text: String) async {
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: text, duration: 0.1, detectedLanguage: "en", audioLengthSeconds: 0.5, modelUsed: .tiny
        )
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()
    }

    func testDictationIsRecordedInHistory() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.frontmostAppResolver.frontmostApp = RunningAppSnapshot(displayName: "Notes", bundleIdentifier: "com.apple.Notes")

        await dictate(appState, mocks, text: "hello there")

        let entry = appState.historyStore.entries.first
        XCTAssertEqual(entry?.status, .completed)
        XCTAssertEqual(entry?.rawText, "hello there")
        XCTAssertEqual(entry?.finalText, mocks.textInjector.lastInjectedText)
        XCTAssertEqual(entry?.appName, "Notes")
    }

    func testHistoryDefaultsToTextWithoutSuccessfulAudio() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VocaMacHistoryDefaults-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (appState, mocks) = AppState.makeTestState(historyStore: DictationHistoryStore(directory: directory))

        XCTAssertTrue(appState.historyEnabled)
        XCTAssertFalse(appState.historyKeepsAudio)

        await dictate(appState, mocks, text: "keep the words")

        let entry = try XCTUnwrap(appState.historyStore.entries.first)
        XCTAssertEqual(entry.finalText, mocks.textInjector.lastInjectedText)
        XCTAssertFalse(entry.hasAudio)
    }

    func testHistoryCanBeTurnedOff() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.historyEnabled = false
        await dictate(appState, mocks, text: "private words")
        XCTAssertTrue(appState.historyStore.entries.isEmpty)
    }

    func testFailedTranscriptionIsKeptAsFailed() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.transcriber.shouldThrow = true
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()

        XCTAssertEqual(appState.historyStore.entries.first?.status, .failed)
        XCTAssertEqual(appState.appStatus, .error)
    }

    func testPasteLastDictationReinjectsTheLastText() async {
        let (appState, mocks) = AppState.makeTestState()
        await dictate(appState, mocks, text: "ship it")
        let delivered = mocks.textInjector.lastInjectedText

        appState.pasteLastDictation()

        XCTAssertEqual(mocks.textInjector.injectCallCount, 2)
        XCTAssertEqual(mocks.textInjector.lastInjectedText, delivered)
    }

    func testPasteLastWithNothingDictatedShowsAMessage() {
        let (appState, mocks) = AppState.makeTestState()
        appState.pasteLastDictation()
        XCTAssertEqual(mocks.textInjector.injectCallCount, 0)
        XCTAssertEqual(appState.appStatus, .error)
    }

    func testShortcutActionsRouteToHandlers() async {
        let (appState, mocks) = AppState.makeTestState()
        await dictate(appState, mocks, text: "again please")
        await appState.handleShortcut(.pasteLastDictation)
        XCTAssertEqual(mocks.textInjector.injectCallCount, 2)
    }

    func testShortcutsAndMouseAreSyncedToTheListener() {
        let (appState, mocks) = AppState.makeTestState()
        XCTAssertEqual(mocks.hotKeyManager.shortcuts[.pasteLastDictation], .defaultPasteLast)
        XCTAssertNil(mocks.hotKeyManager.shortcuts[.handsFreeToggle])

        appState.setShortcut(HotKeyCombo(keyCode: 49, modifiers: .option), for: .handsFreeToggle)
        appState.setShortcut(nil, for: .pasteLastDictation)
        appState.mouseTriggerButton = MouseTriggerButton.back.rawValue
        appState.syncShortcutConfiguration()

        XCTAssertEqual(mocks.hotKeyManager.shortcuts[.handsFreeToggle], HotKeyCombo(keyCode: 49, modifiers: .option))
        XCTAssertNil(mocks.hotKeyManager.shortcuts[.pasteLastDictation])
        XCTAssertEqual(mocks.hotKeyManager.mouseTriggerButton, 3)
    }

    func testEscapeIsArmedOnlyWhileRecording() async {
        let (appState, mocks) = AppState.makeTestState()
        XCTAssertFalse(mocks.hotKeyManager.isCancelKeyArmed)
        await appState.startRecording()
        XCTAssertTrue(mocks.hotKeyManager.isCancelKeyArmed)

        await appState.cancelDictation()
        XCTAssertFalse(appState.isRecording)
        XCTAssertEqual(appState.appStatus, .idle)
        XCTAssertFalse(mocks.hotKeyManager.isCancelKeyArmed)
        XCTAssertNil(mocks.transcriber.lastTranscribedAudioData, "Cancelled audio is never transcribed")
        XCTAssertTrue(appState.historyStore.entries.isEmpty)
    }

    func testEscapeStaysOffWhenDisabled() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.escapeCancelsDictation = false
        await appState.startRecording()
        XCTAssertFalse(mocks.hotKeyManager.isCancelKeyArmed)
        await appState.cancelRecording()
    }

    func testHandsFreeToggleStartsAndStops() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.audioEngine.stopRecordingResult = speech

        await appState.toggleHandsFreeDictation()
        XCTAssertTrue(appState.isRecording)

        await appState.toggleHandsFreeDictation()
        XCTAssertFalse(appState.isRecording)
        XCTAssertEqual(mocks.textInjector.injectCallCount, 1)
    }

    func testHandsFreeSessionStopsOnSilenceInPushToTalkMode() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.activationMode = .pushToTalk
        mocks.audioEngine.stopRecordingResult = speech
        await appState.toggleHandsFreeDictation()

        mocks.audioEngine.onSilenceDetected?()
        for _ in 0..<50 where appState.isRecording {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(appState.isRecording)
    }

    func testRetryTranscribesSavedAudioAgain() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VocaMacRetry-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DictationHistoryStore(directory: directory)
        let (appState, mocks) = AppState.makeTestState(historyStore: store)

        mocks.transcriber.shouldThrow = true
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()
        let failed = try XCTUnwrap(appState.recoverableHistoryEntry)

        mocks.transcriber.shouldThrow = false
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "second time lucky", duration: 0.1, detectedLanguage: "en", audioLengthSeconds: 0.5, modelUsed: .tiny
        )
        let text = await appState.retryHistoryEntry(failed.id)

        XCTAssertNotNil(text)
        XCTAssertEqual(mocks.transcriber.lastTranscribedAudioData?.count, speech.count)
        XCTAssertEqual(store.entry(id: failed.id)?.status, .completed)
        XCTAssertEqual(store.entry(id: failed.id)?.retryCount, 1)
        XCTAssertNil(appState.recoverableHistoryEntry)
    }

    func testClearingHistoryWaitsForTheLaunchLoad() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VocaMacClearAtLaunch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let saved = DictationHistoryStore(directory: directory)
        let id = await saved.begin(audio: speech, target: nil, modelID: "tiny", language: nil, audioSeconds: 0.5)
        saved.complete(id, rawText: "hello", finalText: "Hello.", summary: nil,
                       language: nil, transcriptionSeconds: nil, keepAudio: true)
        await saved.waitForPendingWrites()

        let loading = DictationHistoryStore(directory: directory, loadInBackground: true)
        let (appState, _) = AppState.makeTestState(historyStore: loading)
        await appState.clearHistory().value
        await loading.waitForPendingWrites()

        XCTAssertTrue(loading.entries.isEmpty)
        XCTAssertNil(appState.errorMessage)
        XCTAssertTrue(DictationHistoryStore(directory: directory).entries.isEmpty)
    }

    func testDismissingRecoveryKeepsTheEntry() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VocaMacDismiss-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (appState, mocks) = AppState.makeTestState(historyStore: DictationHistoryStore(directory: directory))
        mocks.transcriber.shouldThrow = true
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()

        let entry = try XCTUnwrap(appState.recoverableHistoryEntry)
        appState.dismissRecovery(entry.id)
        XCTAssertNil(appState.recoverableHistoryEntry)
        XCTAssertNotNil(appState.historyStore.entry(id: entry.id))
    }

    // MARK: Dictionary

    func testReplacementsApplyToDictation() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.addWordReplacement(heard: "get hub", replacement: "GitHub")
        await dictate(appState, mocks, text: "push it to get hub")
        XCTAssertTrue(mocks.textInjector.lastInjectedText?.contains("GitHub") == true,
                      mocks.textInjector.lastInjectedText ?? "")
        XCTAssertEqual(appState.historyStore.entries.first?.rawText, "push it to get hub")
    }

    func testVocabularyAppliesForEveryEngine() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.addVocabularyTerm("VocaMac")
        await dictate(appState, mocks, text: "I use voca mac daily")
        XCTAssertTrue(mocks.textInjector.lastInjectedText?.contains("VocaMac") == true,
                      mocks.textInjector.lastInjectedText ?? "")
    }

    func testScreenContextSpellsIdentifiersInCodeApps() async {
        let reader = MockScreenContextReader()
        reader.text = "let userId = request.userId"
        let (appState, mocks) = AppState.makeTestState(screenContextReader: reader)
        appState.writingStyleDefault = .code
        await dictate(appState, mocks, text: "log the user id")
        XCTAssertEqual(reader.captureCallCount, 1)
        XCTAssertTrue(mocks.transcriber.lastVocabulary?.contains("userId") == true)
        XCTAssertTrue(mocks.textInjector.lastInjectedText?.contains("userId") == true,
                      mocks.textInjector.lastInjectedText ?? "")
    }

    func testWebsiteRuleOverridesBrowserAppRule() async {
        let reader = MockScreenContextReader()
        reader.documentURL = URL(string: "https://docs.example.com/editor")
        let (appState, mocks) = AppState.makeTestState(screenContextReader: reader)
        appState.useScreenContext = false
        appState.writingStyleDefault = .chat
        appState.websiteStyleBindings = [WebsiteStyleBinding(
            hostPattern: "docs.example.com", displayName: "Docs", style: .code
        )]

        await dictate(appState, mocks, text: "open config dot json")

        XCTAssertEqual(reader.documentURLCallCount, 2)
        XCTAssertEqual(mocks.textInjector.lastInjectedText, "open config.json")
        XCTAssertEqual(appState.activeWritingStyle.matchedAppName, "Docs")
    }

    func testWebsiteRuleIsSkippedWhenBrowserNavigatesDuringTranscription() async {
        let reader = MockScreenContextReader()
        reader.documentURLs = [
            URL(string: "https://docs.example.com/editor"),
            URL(string: "https://chat.example.com/room"),
        ]
        let (appState, mocks) = AppState.makeTestState(screenContextReader: reader)
        appState.useScreenContext = false
        appState.writingStyleDefault = .chat
        appState.websiteStyleBindings = [WebsiteStyleBinding(
            hostPattern: "docs.example.com", displayName: "Docs", style: .code
        )]

        await dictate(appState, mocks, text: "open config dot json")

        XCTAssertEqual(reader.documentURLCallCount, 2)
        XCTAssertNotEqual(appState.activeWritingStyle.matchedAppName, "Docs")
    }

    func testScreenContextCanBeTurnedOff() async {
        let reader = MockScreenContextReader()
        let (appState, mocks) = AppState.makeTestState(screenContextReader: reader)
        appState.useScreenContext = false
        await dictate(appState, mocks, text: "anything")
        XCTAssertEqual(reader.captureCallCount, 0)
    }

    func testInjectedTextIsWatchedForCorrections() async {
        let observer = MockCorrectionObserver()
        let (appState, mocks) = AppState.makeTestState(correctionObserver: observer)
        await dictate(appState, mocks, text: "first")
        await appState.startRecording()
        XCTAssertGreaterThanOrEqual(observer.flushCallCount, 2, "Each new dictation flushes the last one")
        await appState.cancelRecording()
    }

    func testSuggestionsCanBeAcceptedOrDismissed() {
        let (appState, _) = AppState.makeTestState()
        appState.learnCorrectionsMode = .suggest
        appState._receiveCorrectionsForTesting([
            .init(heard: "Namratha", corrected: "Namrata"),
            .init(heard: "github", corrected: "GitHub"),
        ])
        XCTAssertEqual(appState.dictionarySuggestions.count, 2)

        let namrata = appState.dictionarySuggestions.first { $0.corrected == "Namrata" }!
        appState.acceptDictionarySuggestion(namrata)
        XCTAssertTrue(appState.vocabularyTerms.contains("Namrata"))
        XCTAssertEqual(appState.wordReplacements.first?.heard, "Namratha")

        let github = appState.dictionarySuggestions.first { $0.corrected == "GitHub" }!
        appState.dismissDictionarySuggestion(github)
        XCTAssertTrue(appState.dictionarySuggestions.isEmpty)

        // A dismissed fix isn't suggested again.
        appState._receiveCorrectionsForTesting([.init(heard: "github", corrected: "GitHub")])
        XCTAssertTrue(appState.dictionarySuggestions.isEmpty)
    }

    func testAutomaticLearningAddsWordsDirectly() {
        let (appState, _) = AppState.makeTestState()
        appState.learnCorrectionsMode = .automatic
        appState._receiveCorrectionsForTesting([.init(heard: "github", corrected: "GitHub")])
        XCTAssertTrue(appState.dictionarySuggestions.isEmpty)
        XCTAssertEqual(appState.vocabularyTerms, ["GitHub"])
        XCTAssertTrue(appState.wordReplacements.isEmpty, "A casing fix needs no replacement")
    }

    func testAnOrdinaryWordIsLearnedAsATermNotAReplacement() {
        let (appState, _) = AppState.makeTestState()
        appState.isKnownWord = { word, _ in ["cloud", "get", "hub"].contains(word) }
        appState.learnCorrectionsMode = .automatic
        // Fixing "cloud" to "Claude" once must not rewrite every cloud.
        appState._receiveCorrectionsForTesting([.init(heard: "cloud", corrected: "Claude")])
        XCTAssertEqual(appState.vocabularyTerms, ["Claude"])
        XCTAssertTrue(appState.wordReplacements.isEmpty)
        // A phrase is still worth a replacement, and so is a word that isn't one.
        appState._receiveCorrectionsForTesting([
            .init(heard: "get hub", corrected: "GitHub"), .init(heard: "Namratha", corrected: "Namrata"),
        ])
        XCTAssertEqual(appState.wordReplacements.map(\.replacement), ["GitHub", "Namrata"])
    }

    func testLearningJudgesOrdinaryWordsInTheDictationsLanguage() {
        let (appState, _) = AppState.makeTestState()
        // "dans" is a word in French, not in English.
        appState.isKnownWord = { word, language in language == "fr" && word == "dans" }
        appState.learnCorrectionsMode = .automatic
        appState._receiveCorrectionsForTesting([.init(heard: "dans", corrected: "Dan", language: "fr")])
        XCTAssertEqual(appState.vocabularyTerms, ["Dan"])
        XCTAssertTrue(appState.wordReplacements.isEmpty)

        // A suggestion remembers its language until it is accepted.
        appState.learnCorrectionsMode = .suggest
        appState._receiveCorrectionsForTesting([.init(heard: "dans", corrected: "Dana", language: "fr")])
        let suggestion = try? XCTUnwrap(appState.dictionarySuggestions.first)
        XCTAssertEqual(suggestion?.language, "fr")
        if let suggestion { appState.acceptDictionarySuggestion(suggestion) }
        XCTAssertTrue(appState.wordReplacements.isEmpty)
    }

    func testScreenTermsReachALiveSessionAfterItStarts() async {
        let reader = MockScreenContextReader()
        reader.text = "let userId = request.userId"
        let (appState, mocks) = AppState.makeTestState(screenContextReader: reader)
        mocks.transcriber.streamingFactory = { language in
            RecordingTranscription(language: language) { chunks in
                for try await _ in chunks {}
                return VocaTranscription(text: "", duration: 0, detectedLanguage: "en", audioLengthSeconds: 0, modelUsed: .tiny)
            }
        }
        appState.overlayStyle = .live
        await appState.startRecording()
        let live = try? XCTUnwrap(mocks.transcriber.lastStreamingLiveVocabulary)
        for _ in 0..<50 where live?.isSettled == false { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(live?.read().contains("userId") == true)
        await appState.cancelRecording()
    }

    func testVocabularyTermsDeduplicateIgnoringCase() {
        let (appState, _) = AppState.makeTestState()
        appState.addVocabularyTerm("github")
        appState.addVocabularyTerm("GitHub")
        XCTAssertEqual(appState.vocabularyTerms, ["GitHub"])
        appState.removeVocabularyTerm("GitHub")
        XCTAssertTrue(appState.vocabularyTerms.isEmpty)
    }
}

// MARK: - Apps kept out of History

@MainActor
final class HistoryExclusionTests: XCTestCase {

    private let speech = [Float](repeating: 0.2, count: 8_000)
    private let onePassword = RunningAppSnapshot(
        displayName: "1Password", bundleIdentifier: "com.1password.1password", processName: "1Password"
    )

    private func dictate(_ appState: AppState, _ mocks: TestMocks, into app: RunningAppSnapshot, text: String) async {
        mocks.frontmostAppResolver.frontmostApp = app
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: text, duration: 0.1, detectedLanguage: "en", audioLengthSeconds: 0.5, modelUsed: .tiny
        )
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()
    }

    func testDictationIntoAnExcludedAppIsTypedButNotSaved() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.addHistoryExcludedApp(AutoPauseAppEntry.from(snapshot: onePassword))

        await dictate(appState, mocks, into: onePassword, text: "my secret note")

        XCTAssertNotNil(mocks.textInjector.lastInjectedText)
        XCTAssertTrue(appState.historyStore.entries.isEmpty)
        // Paste-last still works: it keeps the text in memory only.
        XCTAssertNotNil(appState.lastDictationText)
    }

    func testPasteLastUsesTheExcludedDictationNotAnOlderSavedOne() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.addHistoryExcludedApp(AutoPauseAppEntry.from(snapshot: onePassword))
        await dictate(appState, mocks, into: RunningAppSnapshot(displayName: "Notes", bundleIdentifier: "com.apple.Notes"), text: "groceries")
        await dictate(appState, mocks, into: onePassword, text: "vault note")
        let delivered = mocks.textInjector.lastInjectedText

        XCTAssertEqual(appState.historyStore.entries.count, 1)
        XCTAssertEqual(appState.lastDictationText, delivered)
    }

    func testOtherAppsAreStillSaved() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.addHistoryExcludedApp(AutoPauseAppEntry.from(snapshot: onePassword))

        await dictate(appState, mocks, into: RunningAppSnapshot(displayName: "Notes", bundleIdentifier: "com.apple.Notes"), text: "groceries")

        XCTAssertEqual(appState.historyStore.entries.first?.appName, "Notes")
    }

    func testExcludedAppsPersistAndCanBeRemoved() {
        let (appState, _) = AppState.makeTestState()
        let entry = AutoPauseAppEntry.from(snapshot: onePassword)
        appState.addHistoryExcludedApp(entry)
        appState.addHistoryExcludedApp(entry)
        XCTAssertEqual(appState.historyExcludedApps, [entry])

        appState.removeHistoryExcludedApp(entry)
        XCTAssertTrue(appState.historyExcludedApps.isEmpty)
    }

    func testMatchingUsesBundleIDThenProcessName() {
        let byBundle = AutoPauseAppEntry(id: "com.1password.1password", displayName: "1Password",
                                         bundleIdentifier: "com.1password.1password")
        let byProcess = AutoPauseAppEntry(id: "KeePassXC", displayName: "KeePassXC", processName: "KeePassXC")
        XCTAssertTrue(HistoryExclusion.isExcluded(onePassword, by: [byBundle]))
        XCTAssertTrue(HistoryExclusion.isExcluded(
            RunningAppSnapshot(displayName: "KeePassXC", processName: "KeePassXC"), by: [byProcess]
        ))
        XCTAssertFalse(HistoryExclusion.isExcluded(
            RunningAppSnapshot(displayName: "Notes", bundleIdentifier: "com.apple.Notes"), by: [byBundle, byProcess]
        ))
        XCTAssertFalse(HistoryExclusion.isExcluded(nil, by: [byBundle]))
        XCTAssertFalse(HistoryExclusion.isExcluded(onePassword, by: []))
    }

    func testAppListCodingToleratesBadText() {
        XCTAssertEqual(AppListCoding.decode(nil), [])
        XCTAssertEqual(AppListCoding.decode("not json"), [])
        let entry = AutoPauseAppEntry.from(snapshot: onePassword)
        XCTAssertEqual(AppListCoding.decode(AppListCoding.encode([entry])), [entry])
    }
}

// MARK: - Review follow-ups

@MainActor
final class HistoryExclusionDeliveryTests: XCTestCase {
    private let speech = [Float](repeating: 0.2, count: 8_000)
    private let notes = RunningAppSnapshot(displayName: "Notes", bundleIdentifier: "com.apple.Notes")
    private let vault = RunningAppSnapshot(displayName: "1Password", bundleIdentifier: "com.1password.1password")

    func testSwitchingToAnExcludedAppDuringTranscriptionRemovesTheEntry() async {
        let (appState, mocks) = AppState.makeTestState()
        appState.addHistoryExcludedApp(AutoPauseAppEntry.from(snapshot: vault))
        mocks.frontmostAppResolver.frontmostApp = notes
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "secret words", duration: 0.1, detectedLanguage: "en", audioLengthSeconds: 0.5, modelUsed: .tiny
        )
        mocks.transcriber.transcribeDelayNanoseconds = 200_000_000
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()
        let stop = Task { await appState.stopRecordingAndTranscribe() }
        for _ in 0..<200 where appState.historyStore.entries.isEmpty { await Task.yield() }
        XCTAssertEqual(appState.historyStore.entries.count, 1, "Saved when recording ended in Notes")
        // The user moves to the excluded app before the text arrives.
        mocks.frontmostAppResolver.frontmostApp = vault
        await stop.value

        XCTAssertTrue(appState.historyStore.entries.isEmpty)
        XCTAssertEqual(appState.lastDictationText, mocks.textInjector.lastInjectedText)
    }

    func testAnAppPauseHonorsTheHistorySettingOfBothApps() async {
        for (first, second, saved) in [(notes, vault, 0), (vault, notes, 0), (notes, notes, 1)] {
            let (appState, mocks) = AppState.makeTestState()
            appState.addHistoryExcludedApp(AutoPauseAppEntry.from(snapshot: vault))
            mocks.audioEngine.stopRecordingResult = speech
            mocks.frontmostAppResolver.frontmostApp = first
            await appState.startRecording()
            mocks.frontmostAppResolver.frontmostApp = second
            await appState.stopRecordingAndTranscribe(endsHotKeyToggle: true, cutShort: .pausedForApp)

            XCTAssertEqual(appState.historyStore.entries.count, saved, "\(first.displayName) to \(second.displayName)")
            XCTAssertEqual(appState.heldOutput?.isEmpty, false, "The text is kept in the menu bar either way")
        }
    }

    func testInAppTestDictationDoesNotReplaceTheLastDelivered() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.frontmostAppResolver.frontmostApp = notes
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "real dictation", duration: 0.1, detectedLanguage: "en", audioLengthSeconds: 0.5, modelUsed: .tiny
        )
        mocks.audioEngine.stopRecordingResult = speech
        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()
        let delivered = appState.lastDictationText

        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "settings test", duration: 0.1, detectedLanguage: "en", audioLengthSeconds: 0.5, modelUsed: .tiny
        )
        await appState.startRecording(injectResult: false)
        await appState.stopRecordingAndTranscribe()

        XCTAssertEqual(appState.lastDictationText, delivered)
    }

    func testDictationWhileHistoryIsPausedStaysTheOneToPaste() async {
        let (appState, mocks) = AppState.makeTestState()
        mocks.frontmostAppResolver.frontmostApp = notes
        mocks.audioEngine.stopRecordingResult = speech
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "saved words", duration: 0.1, detectedLanguage: "en", audioLengthSeconds: 0.5, modelUsed: .tiny
        )
        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()

        appState.historyEnabled = false
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "paused words", duration: 0.1, detectedLanguage: "en", audioLengthSeconds: 0.5, modelUsed: .tiny
        )
        await appState.startRecording()
        await appState.stopRecordingAndTranscribe()
        let newest = mocks.textInjector.lastInjectedText
        appState.historyEnabled = true

        XCTAssertEqual(appState.historyStore.entries.count, 1)
        XCTAssertEqual(appState.lastDictationText, newest)
    }
}
