import XCTest
@testable import VocaMac

@MainActor
final class DictationOutputPipelineTests: XCTestCase {
    func testGrammarModeRepairsAgreementAndArticlesThroughThePipeline() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { _ in "She goes to the office every day." }
        let result = await process("she go to office every day", cleaner: cleaner, level: .grammar)
        XCTAssertEqual(result.text, "She goes to the office every day.")
    }

    func testGermanPrepositionSurvivesTheModelsFillerDeletion() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { $0.replacingOccurrences(of: "um ", with: "") }
        let result = await process("wir treffen uns um 5 Uhr", cleaner: cleaner, language: "de")
        XCTAssertTrue(result.text.contains("um 5 Uhr"), result.text)
    }

    private func process(
        _ input: String, cleaner: MockTranscriptCleanup,
        format: WritingStyle = .plain, intent: WritingIntent = .preserve,
        cleanup: WritingCleanupPolicy = .inherit, enabled: Bool = true,
        experimental: Bool = true, snippets: [Snippet] = [], language: String? = "en",
        level: CleanupLevel = .medium, cleanupPrompt: String? = nil
    ) async -> DictationOutputResult {
        await DictationOutputPipeline(cleaner: cleaner, snippets: SnippetExpander()).process(
            input,
            profile: WritingProfile(
                format: format, rules: format.defaultRules, intent: intent,
                cleanup: cleanup, cleanupPrompt: cleanupPrompt
            ),
            snippetList: snippets, cleanupEnabled: enabled, rewritingEnabled: experimental,
            model: .defaultKind, customPrompt: "Custom cleanup instructions",
            cleanupLevel: level,
            language: language, autoCapitalize: true, trailingSpace: false
        )
    }

    func testTheModelSeesTheSpeakersTermsOnThisMacOnly() async {
        let dictionary = DictionaryContext(
            vocabulary: ["Claude", "claude"], replacements: [WordReplacement(heard: "get hub", replacement: "GitHub")],
            contextTerms: ["useEffect", "GitHub"], isKnownWord: { _ in true }
        )
        XCTAssertEqual(DictationOutputPipeline.cleanupGlossary(dictionary), ["Claude", "GitHub", "useEffect"])
        XCTAssertEqual(DictationOutputPipeline.cleanupGlossary(nil), [])

        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { _ in "Then update the **useEffect** hook." }
        let result = await DictationOutputPipeline(cleaner: cleaner, snippets: SnippetExpander()).process(
            "then update the use effect hook",
            options: DictationOutputOptions(
                profile: WritingProfile(format: .plain, rules: WritingStyle.plain.defaultRules),
                snippetList: [], cleanupEnabled: true, rewritingEnabled: false, model: .defaultKind,
                customPrompt: "", language: "en", autoCapitalize: true, trailingSpace: false,
                dictionary: DictionaryContext(vocabulary: [], replacements: [], contextTerms: ["useEffect"],
                                              isKnownWord: { ["then", "update", "the", "use", "effect", "hook"].contains($0) })
            )
        )
        XCTAssertEqual(cleaner.lastGlossary, ["useEffect"])
        XCTAssertEqual(result.text, "Then update the useEffect hook.", "Bold the speaker never dictated is dropped")

        // An endpoint gets the speaker's own Dictionary, never screen text.
        let remote = MockTranscriptCleanup()
        remote.isOnDevice = false
        _ = await DictationOutputPipeline(cleaner: remote, snippets: SnippetExpander()).process(
            "then update the use effect hook",
            options: DictationOutputOptions(
                profile: WritingProfile(format: .plain, rules: WritingStyle.plain.defaultRules),
                snippetList: [], cleanupEnabled: true, rewritingEnabled: false, model: .defaultKind,
                customPrompt: "", language: "en", autoCapitalize: true, trailingSpace: false, dictionary: dictionary
            )
        )
        XCTAssertEqual(remote.lastGlossary, ["Claude", "GitHub"])
    }

    func testACleanSentenceStillGoesToTheModelForADictionaryTerm() async {
        func process(_ text: String, vocabulary: [String], screen: [String] = []) async -> MockTranscriptCleanup {
            let cleaner = MockTranscriptCleanup()
            _ = await DictationOutputPipeline(cleaner: cleaner, snippets: SnippetExpander()).process(
                text,
                options: DictationOutputOptions(
                    profile: WritingProfile(format: .plain, rules: WritingStyle.plain.defaultRules),
                    snippetList: [], cleanupEnabled: true, rewritingEnabled: false, model: .defaultKind,
                    customPrompt: "", language: "en", autoCapitalize: true, trailingSpace: false,
                    dictionary: DictionaryContext(vocabulary: vocabulary, replacements: [], contextTerms: screen,
                                                  isKnownWord: { _ in true }),
                    skipWhenClean: true
                )
            )
            return cleaner
        }
        let close = await process("Ask cloud to review it.", vocabulary: ["Claude"])
        XCTAssertEqual(close.lastGlossary, ["Claude"], "“cloud” may be a misheard Claude")
        let exact = await process("Ask Claude to review it.", vocabulary: ["Claude"])
        XCTAssertNil(exact.lastGlossary, "Already spelled as listed: nothing for the model")
        // A screen term alone doesn't hold a clean dictation for the model.
        let screen = await process("Ask cloud to review it.", vocabulary: [], screen: ["Claude"])
        XCTAssertNil(screen.lastGlossary)
    }

    func testARefusedRewriteSaysWhy() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { _ in "Proceed with merging the pull request." }
        let result = await process("I have reviewed it and we can merge the pull request.",
                                   cleaner: cleaner, intent: .professional)
        XCTAssertTrue(result.summary.contains("Formal rewrite refused — pronouns changed"), result.summary)
        let named = await process("Hey Sarah, I have reviewed it and we can merge the pull request.",
                                  cleaner: cleaner, intent: .professional)
        XCTAssertTrue(named.summary.contains("rewrite refused — a name or protected term was lost"), named.summary)
    }

    func testAPartRefusedBesideARewrittenOneStillSaysWhy() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { text in
            text.hasPrefix("thanks") ? "Thanks for the very quick review." : "Proceed with merging the pull request."
        }
        let result = await process("thanks for the quick review\n\nI think we can merge the pull request now",
                                   cleaner: cleaner, intent: .professional)
        XCTAssertTrue(result.summary.hasPrefix("Formal wording applied"), result.summary)
        XCTAssertTrue(result.summary.contains("rewrite refused for a part — pronouns changed"), result.summary)
    }

    func testTheReadAheadIncludesTheUsersOwnTerms() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.isLoaded = true
        await DictationOutputPipeline(cleaner: cleaner, snippets: SnippetExpander()).warmUp(
            options: DictationOutputOptions(
                profile: WritingProfile(format: .plain, rules: WritingStyle.plain.defaultRules),
                snippetList: [], cleanupEnabled: true, rewritingEnabled: false, model: .defaultKind,
                customPrompt: "", language: "en", autoCapitalize: true, trailingSpace: false,
                dictionary: DictionaryContext(vocabulary: ["Claude"], replacements: [], contextTerms: ["useEffect"],
                                              isKnownWord: { _ in true })
            )
        )
        XCTAssertEqual(cleaner.primedGlossaries, [["Claude"]], "Screen terms aren't known yet")
    }

    /// A tone change may say "I" once where the speaker said it twice, and
    /// drop "and" or "of"; it may not swap who acts, drop a sentence, or
    /// drop a word said twice on purpose.
    func testATonedRewriteKeepsPeopleAndSentencesNotCounts() {
        XCTAssertNil(RewriteValidation.rejectionReason(
            "Hi Linda, I reviewed your pull request and approved it. Thanks a lot.",
            original: "Hey Linda, I have reviewed your pull request and I have approved it. Thanks a lot."
        ))
        XCTAssertNil(RewriteValidation.rejectionReason(
            "Hi Sarah, it looks good to me. We can proceed with merging it.",
            original: "Hey Sarah, it looks good to me. We can go ahead and merge it."
        ))
        XCTAssertEqual(RewriteValidation.rejectionReason(
            "You will send it to me.", original: "I will send it to you."
        ), "pronouns changed")
        // One person standing in for another, with the same pronouns present.
        XCTAssertEqual(RewriteValidation.rejectionReason(
            "I reviewed your patch and you said you should merge it.",
            original: "I reviewed your patch and you said I should merge it."
        ), "pronouns changed")
        // Splitting one sentence doesn't hide another that was dropped.
        XCTAssertEqual(RewriteValidation.rejectionReason(
            "I reviewed your patch. It looks good to me.",
            original: "I reviewed your patch and it looks good to me. Thanks a lot."
        ), "sentence dropped (Thanks a lot.)")
        // A sentence reworded in place is still there.
        XCTAssertNil(RewriteValidation.rejectionReason(
            "I will review your patch tomorrow. That works.",
            original: "I will review your patch tomorrow. Sounds great."
        ))
        // …even when its words were said elsewhere ("work").
        XCTAssertNil(RewriteValidation.rejectionReason(
            "I will review your patch after work. That works.",
            original: "I will review your patch after work. Sounds great."
        ))
        XCTAssertEqual(RewriteValidation.rejectionReason(
            "Review the patch after work. Review the patch after work.",
            original: "Review the patch after work. Thanks a lot."
        ), "sentence dropped (Thanks a lot.)")
        XCTAssertEqual(RewriteValidation.rejectionReason(
            "Hi Linda, I reviewed your pull request and approved it. It will be merged soon.",
            original: "Hey Linda, I have reviewed your pull request and approved it. It will soon be merged. Thanks a lot."
        ), "sentence dropped (Thanks a lot.)")
        XCTAssertNotNil(RewriteValidation.rejectionReason(
            "This is very important.", original: "This is very very important."
        ))
    }

    func testTheTonePromptsKeepTheSpeakersVoice() {
        for intent in [WritingIntent.professional, .casual] {
            let prompt = RewriteValidation.prompt(intent: intent, customCleanup: "")
            XCTAssertTrue(prompt.contains(#""I", "we", and "you" stay as they are"#), intent.rawValue)
            XCTAssertTrue(prompt.contains("Do not summarize, turn sentences into commands"), intent.rawValue)
            XCTAssertFalse(prompt.contains("Do not add greetings"), "The old prompt removed the speaker's greeting")
        }
    }

    func testRawBypassesEveryTransformation() async {
        let cleaner = MockTranscriptCleanup()
        let text = "  um config dot json.\n"
        let result = await process(text, cleaner: cleaner, format: .code, cleanup: .raw)
        XCTAssertEqual(result.text, text)
        XCTAssertEqual(cleaner.loadCallCount, 0)
        XCTAssertEqual(cleaner.cleanCallCount, 0)
    }

    func testNoneLevelSkipsTheCleanupModel() async {
        let cleaner = MockTranscriptCleanup()
        let result = await process("um hello", cleaner: cleaner, level: .none)
        XCTAssertEqual(cleaner.cleanCallCount, 0)
        XCTAssertEqual(result.text, "Um hello", "None keeps every spoken sound")
        XCTAssertEqual(result.summary, "Cleanup level None — formatting only")
    }

    func testHesitationsGoWithoutTheModelInTerminalAndWithCleanupOff() async {
        let terminal = MockTranscriptCleanup()
        let inTerminal = await process("git status um um", cleaner: terminal, format: .terminal)
        XCTAssertEqual(inTerminal.text, "git status")
        XCTAssertEqual(terminal.cleanCallCount, 0, "Terminal still never reaches the model")
        XCTAssertTrue(inTerminal.summary.contains("Terminal style"))
        XCTAssertTrue(inTerminal.summary.contains("removed"))

        let off = await process("hello, um, how are you?", cleaner: MockTranscriptCleanup(), enabled: false)
        XCTAssertEqual(off.text, "Hello, how are you?")
        XCTAssertTrue(off.summary.contains("Smart Cleanup is off"))
    }

    func testHesitationsSurviveWhenARewriteIsRejected() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { _ in "Something completely different." }
        let result = await process("Hi, um, I hope you're good", cleaner: cleaner)
        XCTAssertEqual(result.text, "Hi, I hope you're good")
        XCTAssertTrue(result.summary.hasPrefix("Kept your wording"), result.summary)
    }

    func testLightLevelAndFormattingOnlyKeepHesitations() async {
        let light = await process("um hello", cleaner: MockTranscriptCleanup(), level: .light)
        XCTAssertTrue(light.text.lowercased().contains("um"))
        let formattingOnly = await process("um hello there", cleaner: MockTranscriptCleanup(), cleanup: .off)
        XCTAssertTrue(formattingOnly.text.lowercased().hasPrefix("um"))
    }

    func testUnlabelledTextIsJudgedWithoutItsHesitations() {
        XCTAssertTrue(RewriteValidation.likelyEnglish("hello world um um"))
        XCTAssertTrue(RewriteValidation.likelyEnglish("so um hello"))
        XCTAssertTrue(RewriteValidation.likelyEnglish("Uh"))
        XCTAssertFalse(RewriteValidation.likelyEnglish("wir treffen uns um 5 Uhr"))
    }

    func testEnginesThatReportAutoStillGetHesitationRemoval() async {
        // Parakeet reports "auto" when no language is chosen.
        let result = await process("hello world um um", cleaner: MockTranscriptCleanup(), enabled: false, language: "auto")
        XCTAssertEqual(result.text, "Hello world")
        XCTAssertNil(DictationOutputPipeline.knownLanguage("auto"))
        XCTAssertEqual(DictationOutputPipeline.knownLanguage("en-US"), "en-us")
    }

    func testSpokenCorrectionsResolveWithoutTheModel() async {
        let cleaner = MockTranscriptCleanup()
        let result = await process("let's do it tomorrow, oh, no, Wednesday", cleaner: cleaner, enabled: false)
        XCTAssertEqual(result.text, "Let's do it Wednesday")
        XCTAssertTrue(result.summary.contains("spoken correction applied"), result.summary)
        // Code and Terminal text is only trimmed of filler, never corrected.
        let terminal = await process("deploy Monday, no, Tuesday tonight", cleaner: MockTranscriptCleanup(),
                                     format: .terminal, enabled: false)
        XCTAssertEqual(terminal.text, "deploy Monday, no, Tuesday tonight")
        // Light keeps every word, corrections included.
        let light = await process("let's do it tomorrow, no, Wednesday", cleaner: MockTranscriptCleanup(), enabled: false, level: .light)
        XCTAssertTrue(light.text.contains("tomorrow"))
    }

    func testCutOffWordsGoWithoutTheModel() async {
        let result = await process(
            "Can you tell me with our current changes we supp are supporting streaming in whisper models and if yes how?",
            cleaner: MockTranscriptCleanup(), enabled: false
        )
        XCTAssertEqual(result.text,
                       "Can you tell me with our current changes we are supporting streaming in whisper models and if yes how?")
        XCTAssertTrue(result.summary.contains("cut-off word removed"), result.summary)
        // Terminal keeps its casing and punctuation, but loses the fragment.
        let terminal = await process("can you tell me if we supp are supporting streaming",
                                     cleaner: MockTranscriptCleanup(), format: .terminal, enabled: false)
        XCTAssertEqual(terminal.text, "can you tell me if we are supporting streaming")
        // Light and per-app Formatting only keep every word.
        let light = await process("what we can im improve", cleaner: MockTranscriptCleanup(), enabled: false, level: .light)
        XCTAssertTrue(light.text.contains("im improve"), light.text)
        let off = await process("what we can im improve", cleaner: MockTranscriptCleanup(), cleanup: .off)
        XCTAssertTrue(off.text.contains("im improve"), off.text)
        // A snippet trigger or dictionary term is never a fragment.
        let snippet = await process("my addr address is here", cleaner: MockTranscriptCleanup(), enabled: false,
                                    snippets: [Snippet(trigger: "addr", expansion: "1 Main St")])
        XCTAssertTrue(snippet.text.contains("1 Main St"), snippet.text)
        let unguarded = await process("my addre address is here", cleaner: MockTranscriptCleanup(), enabled: false)
        XCTAssertEqual(unguarded.text, "My address is here")
    }

    /// #389: phrases said twice in a row go without the model, at Medium
    /// and above, in every app that cleans up.
    func testRepeatedPhrasesGoWithoutTheModel() async {
        let result = await process(
            "for voice to voice to text and you can see you can see the the text",
            cleaner: MockTranscriptCleanup(), enabled: false
        )
        XCTAssertEqual(result.text, "For voice to text and you can see the text")
        XCTAssertTrue(result.summary.contains("repeated words removed"), result.summary)
        let light = await process("you can see you can see", cleaner: MockTranscriptCleanup(), enabled: false, level: .light)
        XCTAssertTrue(light.text.lowercased().contains("you can see you can see"), light.text)
        // A command repeats arguments; only sentences lose a repeat.
        let terminal = await process("git add the the docs", cleaner: MockTranscriptCleanup(), format: .terminal, enabled: false)
        XCTAssertEqual(terminal.text, "git add the the docs")
        // Even when the command reads like a sentence: "the" may be a file.
        let sentenceLike = await process("cat the the and other files", cleaner: MockTranscriptCleanup(),
                                         format: .terminal, enabled: false)
        XCTAssertEqual(sentenceLike.text, "cat the the and other files")
    }

    func testRepeatedPhraseRules() {
        let cases: [(String, String)] = [
            ("You can see you can see the result.", "You can see the result."),
            ("and you can see you can see.", "and you can see."),
            ("in the in the morning", "in the morning"),
            ("I want to I want to go", "I want to go"),
            ("go to to the store", "go to the store"),
            ("what what what there is", "what there is"),
            // Meant, or for the model to judge.
            ("thank you, thank you", "thank you, thank you"),
            ("we need to, we need to ship", "we need to, we need to ship"),
            ("come on come on", "come on come on"),
            // Not even shifted inside a run that is meant.
            ("come on come on come on", "come on come on come on"),
            ("you can see you can see you can see you can see the the result", "you can see the result"),
            ("no wait no wait no wait", "no wait no wait no wait"),
            ("no no no", "no no no"),
            ("I know that that works", "I know that that works"),
            ("she had had enough", "she had had enough"),
            ("bye bye", "bye bye"),
            ("cleanup cleanup tab", "cleanup cleanup tab"),
            ("New York New York is a song", "New York New York is a song"),
            ("the code is four two four two", "the code is four two four two"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(WritingStyleEngine.removeRepeatedPhrases(input).text, expected, input)
        }
    }

    func testAFormalRewriteMayDropAnAccidentalCopy() {
        XCTAssertNil(RewriteValidation.rejectionReason(
            "You can see the result.", original: "you can see you can see the result"
        ))
        XCTAssertNotNil(RewriteValidation.rejectionReason(
            "The team builds and ships.", original: "the team builds and the team ships"
        ))
        // Keeping the copy is fine too: the style change is what matters.
        XCTAssertNil(RewriteValidation.rejectionReason(
            "We can, we can resolve this.", original: "We can, we can fix this."
        ))
        // A sentence said twice was said twice.
        XCTAssertNotNil(RewriteValidation.rejectionReason(
            "Do not touch it.", original: "Do not touch it. Do not touch it."
        ))
        XCTAssertEqual(RewriteValidation.collapsingAdjacentRepeats(in: "come on come on come on"),
                       "come on come on come on")
        // A six-word unit that is a three-word phrase twice is no refusal:
        // every copy but the last may go, and a style change is kept.
        XCTAssertEqual(RewriteValidation.collapsingAdjacentRepeats(
            in: "you can see, you can see, you can see, you can see the result"
        ), "you can see the result")
        XCTAssertNil(RewriteValidation.rejectionReason(
            "You can see the outcome.", original: "you can see, you can see, you can see, you can see the result"
        ))
    }

    func testCutOffWordRules() {
        let known: Set<String> = [
            "please", "improve", "sorry", "supporting", "are", "diff", "different", "them", "theme",
            "we", "the", "done", "can", "it", "is", "what", "didn't", "typescript", "use",
            "install", "package", "javascript", "file", "set", "here", "address",
        ]
        let isKnownWord = { known.contains($0) }
        let cases: [(String, String)] = [
            ("can you ple please install", "can you please install"),
            ("what we can im improve", "what we can improve"),
            ("Oh not sor, sorry tomorrow", "Oh not sorry tomorrow"),
            ("we supp are supporting it", "we are supporting it"),
            ("we supp supp are supporting it", "we are supporting it"),
            ("we su supp are supporting it", "we are supporting it"),
            ("it didn didn't work", "it didn't work"),
            // Capitals may be names, even opening a sentence.
            ("Wh what is it? Wh what", "Wh what is it? Wh what"),
            // Vowel-less abbreviations are meant.
            ("install the pkg package", "install the pkg package"),
            ("the js javascript file", "the js javascript file"),
            // A word also used on its own is the speaker's.
            ("set addr here, the addr address", "set addr here, the addr address"),
            ("the addre address", "the address"),
            // Both halves are real words: only the model may judge.
            ("its indicator is diff different", "its indicator is diff different"),
            ("make them theme", "make them theme"),
            // Two letters need the word right after; a sentence end breaks the link.
            ("im the improve", "im the improve"),
            ("we supp. Supporting it", "we supp. Supporting it"),
            // Names, flags, and paths are not fragments.
            ("ask Ple please", "ask Ple please"),
            ("run --supp supporting", "run --supp supporting"),
            // The completion must be a real word.
            ("voca vocamac is done", "voca vocamac is done"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(WritingStyleEngine.removeCutOffWords(input, isKnownWord: isKnownWord).text, expected, input)
        }
        // Mid-sentence capitals are names; in a command, case is data.
        XCTAssertEqual(WritingStyleEngine.removeCutOffWords("it is Supp supporting", isKnownWord: isKnownWord).text,
                       "it is Supp supporting")
        XCTAssertEqual(WritingStyleEngine.removeCutOffWords("Wh what", prose: false, isKnownWord: isKnownWord).text,
                       "Wh what")
        // Terminal text loses the fragment too, keeping its own case.
        XCTAssertEqual(WritingStyleEngine.removeCutOffWords("we supp are supporting it", prose: false, isKnownWord: isKnownWord).text,
                       "we are supporting it")
        XCTAssertEqual(WritingStyleEngine.removeCutOffWords("use tsx use typescript", prose: false, isKnownWord: isKnownWord).text,
                       "use tsx use typescript")
    }

    /// Slips from real dictations to a coding assistant in a terminal, which
    /// a letter or a real-word fragment used to keep in.
    func testLettersPrefixChainsAndRestartsGo() {
        let known: Set<String> = [
            "please", "see", "the", "next", "less", "clutter", "cluttery", "reclaim", "can", "you",
            "a", "minimum", "extract", "extracted", "ex", "have", "build", "save", "backup", "it",
            "make", "look", "shell", "option", "command", "plan", "users", "user", "more", "powerful",
            "power", "and", "send", "file", "xcode", "use", "code", "release",
        ]
        let isKnownWord: (String) -> Bool = { $0.count == 1 || known.contains($0) }
        let cases: [(String, String)] = [
            ("Yes, please s see what we can do", "Yes, please see what we can do"),
            ("prepare for the n next release", "prepare for the next release"),
            ("can you please r reclaim some space", "can you please reclaim some space"),
            ("there is a m minimum latency", "there is a minimum latency"),
            ("see you have ex extract extracted the data", "see you have extracted the data"),
            ("easy to understand and less clutter l less cluttery than now",
             "easy to understand and less cluttery than now"),
            ("make it less clutter less cluttery", "make it less cluttery"),
            // Letters that name something stay.
            ("pick option b build", "pick option b build"),
            ("press command s save", "press command s save"),
            ("use x xcode", "use x xcode"),
            ("the c code", "the c code"),
            ("I want a apple", "I want a apple"),
            // A letter set off by punctuation, or capitalised, isn't a slip.
            ("step b, build it", "step b, build it"),
            ("ask S see", "ask S see"),
            // Deliberate repeats and inflections stay.
            ("more power more powerful", "more power more powerful"),
            // Two things, not a restart: a repeated article, or a plural.
            ("we need the work the workers finished", "we need the work the workers finished"),
            ("fix this test this tests file", "fix this test this tests file"),
            // Any form of the finished word is still a restart.
            ("make it less clutter less cluttered", "make it less cluttered"),
            ("ship big change big changes now", "ship big change big changes now"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(WritingStyleEngine.removeCutOffWords(input, isKnownWord: isKnownWord).text, expected, input)
        }
        // Terminal: only when it reads as sentences, not a command.
        XCTAssertEqual(
            WritingStyleEngine.removeCutOffWords("can you please s see why the build failed", prose: false, isKnownWord: isKnownWord).text,
            "can you please see why the build failed"
        )
        XCTAssertEqual(
            WritingStyleEngine.removeCutOffWords("git commit s save --amend now please", prose: false, isKnownWord: isKnownWord).text,
            "git commit s save --amend now please"
        )
        XCTAssertEqual(
            WritingStyleEngine.removeCutOffWords("cp a s send ./file to the dir", prose: false, isKnownWord: isKnownWord).text,
            "cp a s send ./file to the dir"
        )
        XCTAssertEqual(
            WritingStyleEngine.removeCutOffWords("git push origin s staging release", prose: false, isKnownWord: isKnownWord).text,
            "git push origin s staging release"
        )
        // A tool named anywhere may own any word, so nothing goes.
        XCTAssertEqual(
            WritingStyleEngine.removeCutOffWords("can you run git push origin s staging", prose: false, isKnownWord: isKnownWord).text,
            "can you run git push origin s staging"
        )
        XCTAssertEqual(
            WritingStyleEngine.removeCutOffWords("please git add the docs and s staging", prose: false, isKnownWord: isKnownWord).text,
            "please git add the docs and s staging"
        )
        // Plain prose styles aren't commands.
        XCTAssertEqual(WritingStyleEngine.removeCutOffWords("please s see why git failed", isKnownWord: isKnownWord).text,
                       "please see why git failed")
        // A chain needs sentences too, and never starts from a one-letter word.
        XCTAssertEqual(
            WritingStyleEngine.removeCutOffWords("please check you have ex extract extracted it", prose: false, isKnownWord: isKnownWord).text,
            "please check you have extracted it"
        )
        XCTAssertEqual(
            WritingStyleEngine.removeCutOffWords("ex extract extracted", prose: false, isKnownWord: isKnownWord).text,
            "ex extract extracted"
        )
        XCTAssertEqual(
            WritingStyleEngine.removeCutOffWords("cp a an animal", prose: false, isKnownWord: isKnownWord).text,
            "cp a an animal"
        )
        XCTAssertEqual(WritingStyleEngine.removeCutOffWords("I saw a an animal", isKnownWord: isKnownWord).text,
                       "I saw a an animal")
    }

    func testReadsAsProse() {
        XCTAssertTrue(WritingStyleEngine.readsAsProse("Can you check why the CI job failed on iOS."))
        XCTAssertTrue(WritingStyleEngine.readsAsProse("do an end-to-end audit, and \"fix\" what's broken"))
        XCTAssertFalse(WritingStyleEngine.readsAsProse("git push origin main"))
        XCTAssertFalse(WritingStyleEngine.readsAsProse("git push origin s staging release"))
        XCTAssertFalse(WritingStyleEngine.readsAsProse("can you see why the git push failed"))
        XCTAssertFalse(WritingStyleEngine.readsAsProse("pip install pip pipenv requests numpy"))
        XCTAssertFalse(WritingStyleEngine.readsAsProse("please run ls -la in the src folder"))
        XCTAssertFalse(WritingStyleEngine.readsAsProse("open the file at src/app and fix it"))
        XCTAssertFalse(WritingStyleEngine.readsAsProse("set the value FOO=bar and then restart it"))
        XCTAssertFalse(WritingStyleEngine.readsAsProse("rename config.json to settings and commit it"))
    }

    func testTerminalDictationLosesSlipsWithoutTheModel() async {
        let result = await process(
            "So maybe see where we can improve so that we can make it easy to understand and less clutter l less cluttery that we have now.",
            cleaner: MockTranscriptCleanup(), format: .terminal, enabled: false
        )
        XCTAssertTrue(result.text.hasSuffix("easy to understand and less cluttery that we have now"), result.text)
    }

    func testHesitationRemovalIsEnglishOnly() async {
        let german = await process("wir treffen uns um 5 Uhr", cleaner: MockTranscriptCleanup(), enabled: false, language: "de")
        XCTAssertTrue(german.text.contains(" um 5 Uhr"))
    }

    func testALoneHesitationTypesNothing() async {
        let result = await process("Uh", cleaner: MockTranscriptCleanup())
        XCTAssertEqual(result.text, "")
    }

    func testHesitationCleanupRepairsPunctuationAndCase() {
        let cases: [(String, String)] = [
            ("Hello, um, how are you?", "Hello, how are you?"),
            ("How are you? Um I hope you're good.", "How are you? I hope you're good."),
            ("Um, so we ship Friday", "So we ship Friday"),
            ("hello world, um.", "hello world."),
            ("uh uh okay", "okay"),
            ("Umm, uhh, hmm, erm, uhm", ""),
            ("the summary says 5 mm and humming", "the summary says 5 mm and humming"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(WritingStyleEngine.removeHesitations(input).text, expected, input)
        }
        XCTAssertFalse(WritingStyleEngine.removeHesitations("nothing to remove").removed)
    }

    func testHesitationTakesTheCommaThatSetItOff() {
        let cases: [(String, String)] = [
            // Mid-phrase: the comma was only the hesitation's.
            ("The key for this, uh, cupboard.", "The key for this cupboard."),
            ("We need to, uh, water the plants.", "We need to water the plants."),
            ("Ask whether our, um, table is booked.", "Ask whether our table is booked."),
            ("The parcel is for Ana, not, uh, for Tom.", "The parcel is for Ana, not for Tom."),
            ("Wash the cups and, uh, uh, dry them.", "Wash the cups and dry them."),
            ("Did you walk into, uh, the garden?", "Did you walk into the garden?"),
            ("Please build, uh, the bird house.", "Please build the bird house."),
            ("The shelf must support, uh, heavy books.", "The shelf must support heavy books."),
            ("I left and, um, we closed early.", "I left and we closed early."),
            // The comma is the sentence's own.
            ("Okay, uh, pass the salt.", "Okay, pass the salt."),
            ("She paid with, uh, you know, coins.", "She paid with, you know, coins."),
            ("Bring a coat, uh, because it's cold.", "Bring a coat, because it's cold."),
            ("Yes we can, uh, we should.", "Yes we can, we should."),
            ("I did this, uh, when it broke.", "I did this, when it broke."),
            ("Bring apples, um, oranges, and pears.", "Bring apples, oranges, and pears."),
            ("I bought this, uh, not that.", "I bought this, not that."),
            // No space beside the comma to take its place.
            ("We need to,uh, water the plants.", "We need to water the plants."),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(WritingStyleEngine.removeHesitations(input).text, expected, input)
        }
        // The rules are English; German needs the comma before a clause.
        XCTAssertEqual(
            WritingStyleEngine.removeOtherLanguageHesitations("Das ist etwas, was, ähm, das Kind mag.", language: "de").text,
            "Das ist etwas, was, das Kind mag."
        )
    }

    func testOtherLanguagesLoseOnlyUniversalHesitations() {
        let cases: [(String, String?, String)] = [
            // "um" is German for "at", "em" Portuguese for "in", "am" German for "on the".
            ("Wir treffen uns um 5 Uhr, ähm, am Bahnhof", "de", "Wir treffen uns um 5 Uhr, am Bahnhof"),
            ("Eu moro em Lisboa, hmm, perto do rio", "pt", "Eu moro em Lisboa, perto do rio"),
            ("Alors euh on commence", "fr", "Alors on commence"),
            // The French filler is a word elsewhere, so it needs the language.
            ("Alors euh on commence", nil, "Alors euh on commence"),
            ("Uhm, ja", nil, "Ja"),
            ("öhm das Meeting ist um drei Uhr", "de", "das Meeting ist um drei Uhr"),
            ("hum eu acho que a reunião foi cancelada", "pt", "eu acho que a reunião foi cancelada"),
            ("Ãh, comprei um carro novo", "pt", "Comprei um carro novo"),
            ("comprei um carro novo", "pt", "comprei um carro novo"),
            // Spanish "eh" and "este" are words too ("¿vale, eh?", "este libro").
            ("eh bueno, este libro", "es", "eh bueno, este libro"),
        ]
        for (input, language, expected) in cases {
            XCTAssertEqual(
                WritingStyleEngine.removeOtherLanguageHesitations(input, language: language).text,
                expected, input
            )
        }
    }

    func testStuttersCollapseButDeliberateRepeatsStay() {
        let known: (String) -> Bool = { ["no", "very", "where", "i", "think"].contains($0) }
        let cases: [(String, String)] = [
            ("I I I think so", "I think so"),
            ("wh wh wh where is it", "wh where is it"),
            ("no no no, not that", "no no no, not that"),
            ("it is very very very good", "it is very very very good"),
            ("I I think", "I I think"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(WritingStyleEngine.collapseStutters(input, isKnownWord: known).text, expected, input)
        }
    }

    func testPipelineRemovesUniversalHesitationsInGerman() async {
        let result = await process("Wir treffen uns um 5 Uhr, ähm, am Bahnhof", cleaner: MockTranscriptCleanup(), enabled: false, language: "de")
        XCTAssertEqual(result.text, "Wir treffen uns um 5 Uhr, am Bahnhof")
    }

    func testHesitationRemovalLeavesOtherWhitespaceAlone() {
        // Indentation, double spaces, and line breaks are content in code.
        XCTAssertEqual(
            WritingStyleEngine.removeHesitations("    let x = 1  // um").text,
            "    let x = 1  //"
        )
        XCTAssertEqual(
            WritingStyleEngine.removeHesitations("first  line\num second line\n\tindented").text,
            "first  line\nsecond line\n\tindented"
        )
        XCTAssertEqual(
            WritingStyleEngine.removeHesitations("a  b uh c").text,
            "a  b c"
        )
    }

    func testNamesStayReadableForTheModelAndMustSurvive() {
        let protected = RewriteProtectedText("Hi Sergey, how are you?")
        XCTAssertTrue(protected.text.contains("Sergey"), "Names are not hidden behind tokens")
        XCTAssertEqual(protected.restoreValidated("Hi Sergey, how are you?"), "Hi Sergey, how are you?")
        XCTAssertNil(protected.restoreValidated("How are you?"), "Dropping the name rejects the rewrite")
        XCTAssertNil(protected.restoreValidated("Hi Sergei, how are you?"), "So does respelling it")
    }

    /// One everyday "no" and a single shared word prove nothing to the
    /// rules; only High lets the model resolve it.
    func testHighLevelLetsTheModelResolveWhatTheRulesCannotProve() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { _ in "Use staging cluster." }
        let high = await process("Use staging server, no, staging cluster.", cleaner: cleaner, level: .high)
        XCTAssertEqual(high.text, "Use staging cluster.")
        let medium = await process("Use staging server, no, staging cluster.", cleaner: cleaner, level: .medium)
        XCTAssertEqual(medium.text, "Use staging server, no, staging cluster.")
    }

    /// One name for another is proved by the sentence's shape, so Medium
    /// resolves it without the model.
    func testMediumResolvesANameSwapByRule() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { $0 }
        let medium = await process("Send it to John, no wait, Mary.", cleaner: cleaner, level: .medium)
        XCTAssertEqual(medium.text, "Send it to Mary.")
    }

    func testANameTheModelDropsOrRespellsIsKept() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { _ in "Hi Sergei, thanks for the update." }
        let respelled = await process("hi Sergey thanks for the update", cleaner: cleaner, level: .high)
        XCTAssertEqual(respelled.text, "Hi Sergey, thanks for the update.")
        cleaner.cleanHandler = { _ in "Thanks for the update." }
        let dropped = await process("hi Sergey thanks for the update", cleaner: cleaner, level: .high)
        XCTAssertTrue(dropped.text.contains("Sergey"), dropped.text)
    }

    func testNumericCorrectionsResolveWithOrWithoutTheModel() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { $0 }
        let corrected = await process("meet at 2 actually 3", cleaner: cleaner, level: .high)
        XCTAssertEqual(corrected.text, "Meet at 3")

        let disabled = await process(
            "meet at 2 actually 3", cleaner: MockTranscriptCleanup(), enabled: false, level: .high
        )
        // Rule-based, so Smart Cleanup being off doesn't matter.
        XCTAssertEqual(disabled.text, "Meet at 3")
    }

    func testProfileCleanupPromptOverridesTheGlobalPrompt() async {
        let cleaner = MockTranscriptCleanup()
        _ = await process(
            "hello there", cleaner: cleaner,
            cleanupPrompt: "Keep the app-specific terminology"
        )
        XCTAssertTrue(cleaner.lastPrompt?.contains("Keep the app-specific terminology") == true)
        XCTAssertFalse(cleaner.lastPrompt?.contains("Custom cleanup instructions") == true)
    }

    func testTechnicalFormatsNeverRunModelEvenWithWordingEnabled() async {
        for format in [WritingStyle.code, .terminal] {
            let cleaner = MockTranscriptCleanup()
            let result = await process("open config dot json", cleaner: cleaner, format: format, intent: .professional)
            XCTAssertEqual(result.text, "open config.json")
            XCTAssertEqual(cleaner.cleanCallCount, 0)
        }
    }

    func testLiteralEscapeAtBeginningDoesNotBecomeAFilename() async {
        let result = await process("literally dot json", cleaner: MockTranscriptCleanup(), format: .notes)
        XCTAssertEqual(result.text, "Dot json")
    }

    func testOnePassComposesIntentWithoutCustomPromptConflict() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { _ in "Please send the report today." }
        let result = await process("send the report today", cleaner: cleaner, intent: .professional)
        XCTAssertEqual(result.text, "Please send the report today.")
        XCTAssertEqual(cleaner.cleanCallCount, 1)
        XCTAssertTrue(cleaner.lastPrompt?.contains("professional") == true)
        XCTAssertFalse(cleaner.lastPrompt?.contains("Custom cleanup instructions") == true)
    }

    func testExperimentalGateKeepsCleanupOnly() async {
        let cleaner = MockTranscriptCleanup()
        _ = await process("hello there", cleaner: cleaner, intent: .professional, experimental: false)
        XCTAssertTrue(cleaner.lastPrompt?.contains("Custom cleanup instructions") == true)
        XCTAssertFalse(cleaner.lastPrompt?.contains("clear, professional") == true)
    }

    func testCommandsAndLiteralEscapesCannotBeEatenByCleanup() async {
        for (input, format) in [
            ("literally dot json", WritingStyle.notes),
            ("start bold ship this today end bold", .slack),
            ("line one new line line two", .chat)
        ] {
            let cleaner = MockTranscriptCleanup()
            let result = await process(input, cleaner: cleaner, format: format)
            XCTAssertEqual(cleaner.cleanCallCount, 0)
            XCTAssertEqual(result.text, WritingStyleEngine.format(
                input, style: format, globalAutoCapitalize: true, globalTrailingSpace: false
            ))
        }
    }

    func testChangedFactsAreNeverTakenFromTheModel() async {
        for (input, output) in [
            ("do not deploy today", "Deploy today."),
            ("the meeting is at 15", "The meeting is at 50."),
            ("we might ship today", "We will ship today."),
            ("this is very very useful", "This is very useful."),
            ("can you send the report?", "I sent the report."),
            ("hey can you send the report today", "Sure, I can do that. Could you please provide the report for today?"),
            ("please let me know when you have a chance to review the proposal", "I'll let you know when I have a chance to review the proposal.")
        ] {
            let cleaner = MockTranscriptCleanup()
            cleaner.cleanHandler = { _ in output }
            let result = await process(input, cleaner: cleaner, intent: .professional)
            // Every word the user said survives exactly; at most the model's
            // punctuation is taken. Nothing is "rejected" whole.
            let words = { (text: String) in RewriteValidation.substrings(#"[\p{L}\p{N}']+"#, in: text.lowercased()) }
            XCTAssertEqual(words(result.text), words(input), input)
            XCTAssertFalse(result.summary.contains("rejected"), input)
        }
    }

    func testTechnicalSpansSurviveModelAndFinalCapitalization() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { $0 }
        let input = "readme.md belongs to myUser at user@example.com with 15 retries"
        let result = await process(input, cleaner: cleaner)
        XCTAssertEqual(result.text, input)
        XCTAssertFalse(cleaner.lastCleanedText?.contains("readme.md") == true)
        XCTAssertTrue(cleaner.lastCleanedText?.contains("VOCAKEEP") == true)
    }

    func testSnippetTriggerIsMatchedBeforeRewriteAndExpansionIsExact() async {
        let cleaner = MockTranscriptCleanup()
        // "um" is removed before the model; the model sees "send …".
        cleaner.cleanHandler = { $0.hasPrefix("send") ? "Please " + $0 : $0 }
        let result = await process(
            "um send my signature", cleaner: cleaner, intent: .professional,
            snippets: [Snippet(trigger: "my signature", expansion: "alice@example.com\nEngineering\n")]
        )
        XCTAssertEqual(result.text, "Please send alice@example.com\nEngineering\n")
        XCTAssertFalse(cleaner.lastCleanedText?.contains("my signature") == true)
        XCTAssertFalse(cleaner.lastCleanedText?.contains("alice@example.com") == true)
    }

    func testFocusChangeHoldsResultAndTemporaryOverrideDoesNotPersist() async {
        let (state, mocks) = AppState.makeTestState()
        let mail = RunningAppSnapshot(displayName: "Mail", bundleIdentifier: "com.apple.mail")
        mocks.frontmostAppResolver.frontmostApp = mail
        mocks.transcriptCleanup.cleanHandler = { text in
            mocks.frontmostAppResolver.frontmostApp = RunningAppSnapshot(
                displayName: "Terminal", bundleIdentifier: "com.apple.Terminal"
            )
            return text
        }
        state.transcriptCleanupEnabled = true
        state.useNextWritingFormat(.chat)
        mocks.audioEngine.stopRecordingResult = Array(repeating: Float(0.1), count: 16_000)
        mocks.transcriber.mockTranscriptionResult = VocaTranscription(
            text: "send the report", duration: 1, detectedLanguage: "en", audioLengthSeconds: 1, modelUsed: .tiny
        )
        state.isRecording = true
        state.appStatus = .recording
        await state.stopRecordingAndTranscribe()
        XCTAssertNil(mocks.textInjector.lastInjectedText)
        XCTAssertNotNil(state.heldOutput)
        XCTAssertEqual(state.appStatus, .error)
        XCTAssertNil(state.nextWritingProfile)
        XCTAssertTrue(state.writingStyleBindings.isEmpty)
    }

    func testMissingModelAndUnsupportedLanguageUseFallback() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.downloadedKinds = []
        let missing = await process("hello", cleaner: cleaner, intent: .casual)
        XCTAssertTrue(missing.summary.contains("download"))
        let hindi = await process("कल deploy मत करना।", cleaner: cleaner, intent: .professional, language: "hi")
        XCTAssertEqual(hindi.text, "कल deploy मत करना।")
        XCTAssertEqual(cleaner.cleanCallCount, 0)
    }

    func testTokensCannotBeDroppedDuplicatedOrReordered() {
        let protected = RewriteProtectedText("send 15 to user@example.com")
        XCTAssertEqual(protected.restoreValidated(protected.text), "send 15 to user@example.com")
        XCTAssertNil(protected.restoreValidated("send 15"))
        XCTAssertNil(protected.restoreValidated(protected.text + " VOCAKEEP0END"))
        XCTAssertNil(protected.restoreValidated("send VOCAKEEP1END to VOCAKEEP0END"))
        let collision = RewriteProtectedText("VOCAKEEP0END send 15")
        XCTAssertEqual(collision.restoreValidated(collision.text), "VOCAKEEP0END send 15")
    }

    func testLegacyBindingsDecodeWithoutEnablingRewrite() throws {
        let data = Data(#"{"id":"mail","displayName":"Mail","style":"email"}"#.utf8)
        let binding = try JSONDecoder().decode(AppStyleBinding.self, from: data)
        XCTAssertEqual(binding.intent, .preserve)
        XCTAssertEqual(binding.cleanup, .inherit)
        var configured = binding
        configured.intent = .casual
        configured.cleanup = .off
        let roundtrip = try JSONDecoder().decode(AppStyleBinding.self, from: JSONEncoder().encode(configured))
        XCTAssertEqual(roundtrip, configured)
    }

    func testPlainTextDestinationsDoNotPromiseRichTextByPastingMarkdown() {
        XCTAssertEqual(WritingStyle.email.defaultRules.emphasisDialect, .none)
        for id in ["com.apple.Notes", "com.culturedcode.ThingsMac"] {
            let suggestion = WritingStyleCatalog.suggestions.first { $0.bundleIdentifier == id }
            XCTAssertEqual(suggestion?.binding.effectiveRules.emphasisDialect, EmphasisDialect.none)
        }
        XCTAssertEqual(WritingStyle.notes.defaultRules.emphasisDialect, .markdown)
    }

    func testDisabledProfilesRetainGlobalCleanup() async {
        let resolved = WritingStyleResolver.resolve(
            target: nil, bindings: [], defaultStyle: .terminal, isEnabled: false, defaultIntent: .professional
        )
        XCTAssertEqual(resolved.profile.intent, .preserve)
        XCTAssertTrue(resolved.profile.allowsRewrite)
    }

    func testRebindingFormatPreservesWordingAndCleanupPreferences() {
        let (state, mocks) = AppState.makeTestState()
        let mail = RunningAppSnapshot(displayName: "Mail", bundleIdentifier: "com.apple.mail")
        mocks.frontmostAppResolver.frontmostApp = mail
        var binding = AppStyleBinding.from(snapshot: mail, style: .email)
        binding.intent = .professional
        binding.cleanup = .off
        state.writingStyleBindings = [binding]
        state.bindFrontmostApp(to: .chat)
        XCTAssertEqual(state.writingStyleBindings.first?.style, .chat)
        XCTAssertEqual(state.writingStyleBindings.first?.intent, .professional)
        XCTAssertEqual(state.writingStyleBindings.first?.cleanup, .off)
    }

    func testOneOffFormatAndWordingSelectionsComposeInEitherOrder() {
        let (state, _) = AppState.makeTestState()

        state.useNextWritingIntent(.casual)
        state.useNextWritingFormat(.chat)
        XCTAssertEqual(state.nextWritingProfile?.format, .chat)
        XCTAssertEqual(state.nextWritingProfile?.intent, .casual)
        XCTAssertEqual(state.nextWritingProfile?.cleanup, .inherit)

        state.useRawForNextDictation()
        state.useNextWritingFormat(.email)
        state.useNextWritingIntent(.professional)
        XCTAssertEqual(state.nextWritingProfile?.format, .email)
        XCTAssertEqual(state.nextWritingProfile?.intent, .professional)
        XCTAssertEqual(state.nextWritingProfile?.cleanup, .inherit)
    }
}

// MARK: - Romanized Hindi

extension DictationOutputPipelineTests {
    func testRomanizedHindiSkipsTheCleanupModel() async {
        let cleaner = MockTranscriptCleanup()
        // What the model did to a real Voca Hinglish dictation.
        cleaner.cleanHandler = { _ in "Aur, batao, kya aajkal pankha *kahan* hai? Kitne mukadme *hoge* us par?" }
        let spoken = "Aur batao, pankha kahaan hai aajkal? Kitne mukdame ho gae us par?"

        let result = await process(spoken, cleaner: cleaner, language: "hi-Latn", level: .high)

        XCTAssertEqual(result.text, spoken)
        XCTAssertEqual(cleaner.cleanCallCount, 0)
        XCTAssertTrue(result.summary.contains("Romanized text kept as written"), result.summary)
    }

    func testRomanizedHindiStillLosesUniversalHesitations() async {
        let result = await process("Umm haan thik hai.", cleaner: MockTranscriptCleanup(), language: "hi-Latn")
        XCTAssertEqual(result.text, "Haan thik hai.")
    }
}

// MARK: - Pieces

extension DictationOutputPipelineTests {
    private func pieces(_ texts: [String]) -> [TranscribedPiece] {
        texts.enumerated().map { index, text in
            TranscribedPiece(range: (index * 16_000)..<((index + 1) * 16_000), text: text, language: "en")
        }
    }

    private func options(format: WritingStyle = .plain, intent: WritingIntent = .preserve) -> DictationOutputOptions {
        DictationOutputOptions(
            profile: WritingProfile(format: format, rules: format.defaultRules, intent: intent),
            snippetList: [], cleanupEnabled: true, rewritingEnabled: true,
            model: .defaultKind, customPrompt: "Custom cleanup instructions",
            language: "en", autoCapitalize: true, trailingSpace: true
        )
    }

    func testPiecesGiveTheSameTextAsTheWholeWhenTheModelChangesNothing() async {
        let cases: [[String]] = [
            ["so um I was thinking we could ship it on friday.", "then maybe after the review we talk."],
            ["meet me at readme.md on the 15th, okay?", "email alice@example.com about it.", "um thanks"],
            ["first part without punctuation", "second part also without it"],
        ]
        for texts in cases {
            let wholeCleaner = MockTranscriptCleanup()
            wholeCleaner.cleanHandler = { $0 }
            let pieceCleaner = MockTranscriptCleanup()
            pieceCleaner.cleanHandler = { $0 }
            let joined = TranscribedPiece.join(texts)
            let whole = await DictationOutputPipeline(cleaner: wholeCleaner, snippets: SnippetExpander())
                .process(joined, options: options())
            let split = await DictationOutputPipeline(cleaner: pieceCleaner, snippets: SnippetExpander())
                .process(joined, options: options(), pieces: pieces(texts))
            XCTAssertEqual(split.text, whole.text, "\(texts)")
            XCTAssertEqual(split.summary, whole.summary, "\(texts)")
            XCTAssertEqual(pieceCleaner.cleanCallCount, texts.count, "\(texts)")
        }
    }

    func testRejectedPieceKeepsItsWordsAndTheOthersAreStillCleaned() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { text in
            text.contains("ship") ? "Something else entirely." : text.replacingOccurrences(of: "if if", with: "if")
        }
        let texts = ["we will ship it on friday.", "tell me if if the review comes after that."]
        let output = await DictationOutputPipeline(cleaner: cleaner, snippets: SnippetExpander())
            .process(TranscribedPiece.join(texts), options: options(), pieces: pieces(texts))
        XCTAssertEqual(output.text, "We will ship it on friday. Tell me if the review comes after that. ")
        XCTAssertTrue(output.summary.hasPrefix("Cleaned up"), output.summary)
        XCTAssertTrue(output.summary.contains("1 of 2 parts kept as spoken"), output.summary)
    }

    func testEveryPieceKeptGivesTheExactFormattingFallback() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { _ in "Something else entirely." }
        let texts = ["we will ship it on friday.", "the review comes after that."]
        let joined = TranscribedPiece.join(texts)
        let whole = await DictationOutputPipeline(cleaner: MockTranscriptCleanup(), snippets: SnippetExpander())
            .process(joined, options: DictationOutputOptions(
                profile: options().profile, snippetList: [], cleanupEnabled: false, rewritingEnabled: true,
                model: .defaultKind, customPrompt: "", language: "en", autoCapitalize: true, trailingSpace: true
            ))
        let output = await DictationOutputPipeline(cleaner: cleaner, snippets: SnippetExpander())
            .process(joined, options: options(), pieces: pieces(texts))
        XCTAssertEqual(output.text, whole.text)
        XCTAssertTrue(output.summary.hasPrefix("Kept your wording"), output.summary)
    }

    func testTechnicalPiecesOnlyLoseFiller() async {
        let cleaner = MockTranscriptCleanup()
        cleaner.cleanHandler = { $0.replacingOccurrences(of: "with with", with: "with") }
        let texts = ["git commit with with the message fix the build", "then push it to the main branch"]
        let output = await DictationOutputPipeline(cleaner: cleaner, snippets: SnippetExpander())
            .process(TranscribedPiece.join(texts), options: options(format: .terminal), pieces: pieces(texts))
        XCTAssertFalse(output.text.contains("with with"), output.text)
        XCTAssertTrue(output.text.contains("then push it to the main branch"), output.text)
        XCTAssertEqual(cleaner.previewCallCount, 2, "Code and Terminal never count toward the give-up limit")
    }

    func testSlicesFollowThePiecesInThePreparedText() {
        let texts = ["Hello there.", "How are you?", "Fine."]
        let slices = DictationOutputPipeline.slices(
            of: "Hello there. How are you? Fine.", pieces: pieces(texts), prepare: { $0 }
        )
        XCTAssertEqual(slices.map(\.text), texts)
        XCTAssertEqual(slices.map(\.separatorBefore), ["", " ", " "])
    }

    func testPieceThatVanishedHasNoSlice() {
        let prepare: (String) -> String = {
            $0.replacingOccurrences(of: "um ", with: "").replacingOccurrences(of: "um", with: "")
        }
        let slices = DictationOutputPipeline.slices(
            of: "One two. Three four.", pieces: pieces(["One two.", "um", "Three four."]), prepare: prepare
        )
        XCTAssertEqual(slices.map(\.text), ["One two.", "Three four."])
    }

    func testStageThatWorksAcrossABoundaryJoinsThosePieces() {
        // A correction in the third piece reaches back into the second.
        let prepare: (String) -> String = { text in
            text.replacingOccurrences(of: "at 2. No, 3.", with: "at 3.")
        }
        let texts = ["First sentence here.", "Let's meet at 2.", "No, 3.", "See you."]
        let whole = prepare(TranscribedPiece.join(texts))
        let slices = DictationOutputPipeline.slices(of: whole, pieces: pieces(texts), prepare: prepare)
        XCTAssertEqual(slices.map(\.text), ["First sentence here.", "Let's meet at 3.", "See you."])
    }

    func testPlaceholdersNumberedPerPieceStillMatch() {
        let whole = "Mail \u{E000} now. Call \u{E001} later."
        let prepare: (String) -> String = { $0.replacingOccurrences(of: "X", with: "\u{E000}") }
        let slices = DictationOutputPipeline.slices(
            of: whole, pieces: pieces(["Mail X now.", "Call X later."]), prepare: prepare
        )
        XCTAssertEqual(slices.map(\.text), ["Mail \u{E000} now.", "Call \u{E001} later."])
    }

    func testUnmatchedTextStaysOneSlice() {
        let slices = DictationOutputPipeline.slices(
            of: "Completely different", pieces: pieces(["One.", "Two."]), prepare: { $0 }
        )
        XCTAssertEqual(slices, [DictationOutputPipeline.wholeSlice(of: "Completely different")])
    }

    func testConcatenatedMasksAreRenumbered() throws {
        let base = TextPlaceholder.identifierBase
        let first = try XCTUnwrap(TextPlaceholder.character(at: 0, base: base))
        let second = try XCTUnwrap(TextPlaceholder.character(at: 1, base: base))
        let parts = [
            MaskedText(text: "a \(first)", replacements: ["x.md"], base: base),
            MaskedText(text: "b \(first)", replacements: ["y.md"], base: base),
        ]
        let combined = try XCTUnwrap(DictationOutputPipeline.concatenate(parts, separators: [" "]))
        XCTAssertEqual(combined.text, "a \(first) b \(second)")
        XCTAssertEqual(combined.restore(in: combined.text), "a x.md b y.md")
    }
}
