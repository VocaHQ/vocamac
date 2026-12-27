# Speech models

VocaMac runs four on-device speech engines plus an optional Custom Endpoint, and picks among them in **Settings → Speech Model**, where models are grouped by engine. Local engines run on this Mac. Custom Endpoint uploads each recording to the server you configure.

Models download once when you choose them and are cached locally: Whisper and Parakeet from Hugging Face, the specialized models from sherpa-onnx's model releases. Tiny Whisper ships with the app.

## Parakeet — fastest, recommended for dictation

NVIDIA Parakeet TDT models running as CoreML on the Apple Neural Engine (via [FluidAudio](https://github.com/FluidInference/FluidAudio)).

| Model | Size | Speed | Languages |
|-------|------|-------|-----------|
| **Parakeet Ultra** | ~632 MB | ⚡⚡⚡⚡⚡ | Parakeet v3 post-trained by moondream: more accurate at the same speed, same 25 European languages |
| **Parakeet v3** | ~483 MB | ⚡⚡⚡⚡⚡ | 25 European languages, auto-detected |
| **Parakeet Unified** | ~614 MB | ⚡⚡⚡⚡⚡ | English only, NVIDIA's newest Parakeet: punctuation, capitals, and numbers written as digits |
| **Parakeet 110M** | ~227 MB | ⚡⚡⚡⚡⚡ | English only, smaller download and faster first load |
| **Nemotron Unified** | ~626 MB | ⚡⚡⚡⚡⚡ | 25 European languages with punctuation and capitals: NVIDIA's multilingual build of Parakeet Unified ([OpenMDW-1.1](https://github.com/OpenMDW/OpenMDW/blob/main/1.1/LICENSE.OpenMDW-1.1)) |
| **SenseVoice Neural Engine** | ~240 MB | ⚡⚡⚡⚡⚡ | Chinese, Japanese, Korean, Cantonese, English: the SenseVoice model, as CoreML on the Neural Engine, up to 30 s in one pass |
| **Cohere Transcribe 2.0 Nano** | ~454 MB | ⚡⚡⚡⚡⚡ | The same 14 languages as Cohere Transcribe below, and it detects which one you speak. Cohere's 450M model (released 2026-12-07, [Apache-2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano)) as CoreML on the Neural Engine |

Onboarding suggests **Parakeet Unified** for English (110M where Unified doesn't fit), and **Parakeet v3** for Parakeet's other European languages that have no specialist below, including Spanish, German and French (see [Superseded models](#superseded-models)). On a 45-sentence English set spoken by five macOS voices, scored after normalizing how numbers are written, the Parakeet models made these errors:

| Model | Word error rate | Decode per sentence (warm, M1 Pro) |
|-------|-----------------|------------------------------------|
| Parakeet Unified | 1.6 % | 0.18 s |
| Parakeet v3 | 2.2 % | 0.10 s |
| Parakeet Ultra | 2.8 % | 0.10 s |
| Parakeet 110M | 4.7 % | 0.05 s |

Onboarding suggests **SenseVoice Neural Engine** for Chinese, Japanese and Korean (see [Retired in December 2026](#retired-in-december-2026)). Nemotron Unified is not suggested yet: it has not been measured against v3 on recorded speech in its languages. Nemotron takes its language at load (the one you pick, or your only spoken language, or automatic language ID), so changing the language reloads it. FluidInference's model card reports its int8 encoder, which VocaMac uses, a little worse than fp16 on French (8.6 against 6.9 % on five FLEURS clips).

### Transcribe as you speak (Parakeet Unified and Nemotron Unified)

Settings › System › **Transcribe as you speak** loads the streaming export of either Unified model instead of the batch one: audio is decoded each second while you talk (2.08 s behind you), and the streamed transcript is the result, so at stop only the last window is left. It is off by default. The streaming encoder is a second download (~592 MB for Parakeet Unified, ~596 MB for Nemotron), and NVIDIA reports it slightly less accurate than the batch export (6.14 % against 5.91 % average WER on the Open ASR Leaderboard sets). Silence and hallucination checks run on the whole recording at stop, as on the batch path; Process while speaking is skipped for these models while it is on.

Measured on an M1 Pro (Parakeet Unified, int8, warm), 30 clips: 10 macOS-voice sentences with references and 20 real dictations of 2–31 s:

| | Batch export | Streaming export |
|---|---|---|
| Wait after stop, median | 0.20 s | 0.10 s |
| Wait after stop, longest (30.6 s dictation) | 0.96 s | 0.23 s |
| Word error rate, 10 synthetic sentences | 8.6 % | 8.6 % (identical text) |
| Words that differ from the batch text, all 30 clips | — | 9 of 468 (1.9 %) |

The 8.6 % is mostly numbers written as digits against a reference that spells them out. The differences on real dictations go both ways ("togle", "Vocar Mac" against the batch text's "toggle", "voca max"). Twenty recordings from one speaker is a small sample; the streaming export's accuracy on long or noisy dictation is not measured.

Nemotron Unified on the same 30 clips, prompted with English: 6.3 % (batch) and 7.0 % (streaming) on the synthetic sentences, and a median wait after stop of 0.28 s (batch) against 0.12 s (streaming). Its batch export dropped the last four words of the 30.6 s dictation; the streaming export kept them. It was not measured in any other language.

Synthetic speech is a weak stand-in for real voices. FluidAudio's published numbers on real speech put Ultra ahead of v3 (LibriSpeech test-clean 2.13 vs 2.27 %, FLEURS 11.67 vs 14.81 %), so Ultra stays in the catalog. The suggestion changes only when a measurement on recorded speech favours it.

## Whisper — widest language coverage

OpenAI Whisper models via WhisperKit's CoreML format. The only engine that supports **translation to English**. Dictionary vocabulary is a recognition hint for Whisper, Apple Speech, Qwen3 ASR, and Parakeet (through a ~98 MB vocabulary boost model, fetched on its own once the Dictionary has words); every engine gets the spelling fixes after transcription. The app auto-detects your hardware and recommends a variant.

| Model | Size | Memory | Quality | Best For |
|-------|------|--------|---------|----------|
| **Tiny** | 77 MB | ~0.5 GB | Good | Fastest; short commands and quick notes. Ships with the app |
| **Base** | 147 MB | ~1 GB | Better | A small step up in accuracy for very little extra weight |
| **Small** | 487 MB | ~1.5 GB | Great | A sensible default on 8 GB Macs |
| **Small (Compact)** | 217 MB | ~1 GB | Great | Whisper Small palettized by Argmax: under half the download, same languages and translation. Never suggested ([Smaller downloads](#smaller-downloads)) |
| **Large v3 Turbo (Compact)** | 646 MB | ~2 GB | Excellent | The best accuracy-per-second trade-off for most people |
| **Large v3 (Compact)** | 948 MB | ~2.1 GB | Best | The original Large v3, palettized by Argmax. Translates to English, which Turbo does not. Slower than Turbo (32 decoder layers against 4). Not suggested; pick it by hand |
| **Voca Hinglish** | 824 MB | ~1.5 GB | Best for Hindi | Hindi speech written in Roman script ([Oriserve's Hindi2Hinglish Apex](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Apex) fine-tune of Large v3 Turbo, 8-bit compressed and [hosted by VocaHQ](https://huggingface.co/VocaHQ/whisperkit-coreml)) |

Sizes are on disk; memory is the app's own estimate for a load from CoreML's cache (`ModelSize.fileSizeBytes` and `ramRequiredGB`). A first load on a new macOS build compiles the model for the Neural Engine and needs more. Medium, the uncompressed Large v3 and Turbo builds, and the builds retired in December 2026 (see [Retired in December 2026](#retired-in-december-2026)) still load for anyone who has them selected but are no longer listed.

Voca Hinglish always decodes as English, which is how it was trained to write romanized Hindi, so it ignores the language setting.

## Apple Speech — managed by macOS (macOS 26+)

Apple's on-device SpeechAnalyzer engine. Assets are managed by macOS (language packs may download on first use) and are not stored in VocaMac's model folder. Covers roughly 30 locales.

## Specialized (ONNX) — niche needs

Community models via [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx). These run on the **CPU**, so on Apple Silicon prefer Parakeet unless you need one of these specifically.

| Model | Size | Best For |
|-------|------|----------|
| **Moonshine v2 Tiny** | ~44 MB | Very low-RAM Macs, English |
| **Moonshine v2 Base** | ~142 MB | Low-RAM Macs, English |
| **GigaAM v4** | ~248 MB | Russian, and English, with punctuation ([MIT](https://github.com/salute-developers/GigaAM)) |
| **Canary 180M Flash** *(legacy)* | ~207 MB | Kept for anyone who already uses it; no longer listed. Parakeet v3 is faster in Spanish, German and French, and more accurate across the three (French alone was within one error) |
| **Qwen3 ASR 0.6B** | ~1 GB | Accurate transcription across 30 languages and Chinese dialects |
| **Rumble-2-Flash** | ~659 MB | 45 languages, including Hindi, Bengali and Cantonese: Reson8's re-training of Qwen3 ASR 0.6B ([Apache-2.0](https://huggingface.co/Reson8/Rumble-2-Flash)). Needs sherpa-onnx 2.0.4, which fixed its prompt |
| **Cohere Transcribe** | ~2.9 GB | The most accurate model on the set above (1.2 % word error rate, 0.40 s per sentence), in 14 languages: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish, Vietnamese. Needs about 4.5 GB of memory and takes about 5 s to load. |

Cohere Transcribe has no language detection: it transcribes in the language chosen in Settings, or English when that is Automatic or a language it doesn't know. It is only suggested to someone who speaks exactly one of its languages.

When the transcription language is Automatic and you list two or more languages that Cohere Transcribe or Canary support (Settings › Language), VocaMac picks one of them for each dictation with Whisper Tiny's language detection on the first 10 seconds, choosing only among your languages. This needs Whisper Tiny on the Mac (it ships with the app) and is skipped for recordings under a second, for the live overlay, and for Process while speaking pieces, which keep the language the model loaded with. The first dictation after the model loads may still use that language while language detection loads.

Not offered yet: Qwen3 ASR 1.7B and Moonshine v2 Small and Medium (including the Moonshine Streaming builds) have no sherpa-onnx release export as of sherpa-onnx 2.0.4 (2026-12-09); only community uploads exist, which VocaMac does not pin to. Moonshine Tiny and Base above are already the v2 builds.

Recordings longer than a model's single-pass limit are split at natural pauses and decoded segment by segment, since these models — unlike Whisper and Parakeet — do not chunk internally.

> **Note:** SenseVoice (both builds), Canary, Cohere Transcribe and Nemotron Unified fix their language when the model loads, so changing the transcription language reloads the active model (Canary and Cohere can still be switched per dictation by the language detection above). Whisper and Parakeet take the language per transcription.

> **Note:** Of these, only Qwen3 ASR and Rumble-2-Flash take Dictionary words as a recognition hint. Moonshine, SenseVoice, GigaAM, and Canary have no way to listen for a word, so for them the Dictionary only fixes spellings after transcription: a near-miss of a listed term, or a run of words that sounds exactly like one.

## Superseded models

On 2026-11-10 the models the 2026 model survey flagged as likely outdone were checked against the model that would replace each, with the accuracy harness ([ACCURACY.md](ACCURACY.md)). The clips are synthetic `say` speech: 12 English sentences in three voices (Samantha, Daniel, Eddy), and 8 sentences per language in two voices each for Spanish (Mónica, Paulina), German (Anna, Eddy) and French (Thomas, Jacques). M1 Pro, 16 GB, with other builds running, so the timings are relative. WER folds numbers as described in ACCURACY.md.

| Language | Model | WER (errors / words) | Warm decode per clip |
|---|---|---|---|
| English | Parakeet Unified | 0.2 % (1 / 501) | 0.24 s |
| English | Parakeet v2 | 0.2 % (1 / 501) | 0.21 s |
| English | Moonshine v2 Base | 0.6 % (3 / 501) | 0.15 s |
| English | Moonshine v2 Tiny | 2.0 % (10 / 501) | 0.14 s |
| Spanish | Parakeet v3 | 1.7 % (3 / 178) | 0.12 s |
| Spanish | Nemotron Unified | 1.7 % (3 / 178) | 0.27 s |
| Spanish | Canary 180M Flash | 3.4 % (6 / 178) | 0.31 s |
| German | Parakeet v3 | 3.8 % (6 / 158) | 0.11 s |
| German | Nemotron Unified | 7.0 % (11 / 158) | 0.24 s |
| German | Canary 180M Flash | 10.8 % (17 / 158) | 0.44 s |
| French | Nemotron Unified | 10.2 % (18 / 176) | 0.29 s |
| French | Canary 180M Flash | 10.2 % (18 / 176) | 0.58 s |
| French | Parakeet v3 | 10.8 % (19 / 176) | 0.12 s |

Decisions:

- **Canary 180M Flash is legacy.** Over the three languages it made 41 errors in 512 words, against 28 for Parakeet v3 and 32 for Nemotron Unified, and it was the slowest in every language. It also lost the first word of 4 of its 48 clips; the others lost none. It still loads for anyone who has it selected, and its download still shows under On this Mac, but the picker and suggestions no longer offer it. Spanish, German and French now get Parakeet v3 in onboarding.
- **Parakeet v2 stays.** It tied Parakeet Unified on accuracy and was no slower; synthetic English is too easy to separate them.
- **Moonshine v2 Tiny and Base stay.** They are less accurate than Parakeet Unified but decode faster, and at 44 MB and 142 MB they remain the smallest English options for Macs short on memory.
- **Nemotron Unified is still not suggested.** Parakeet v3 matched or beat it on two of the three languages at about half the decode time. Synthetic speech favours clean articulation; recorded speech may rank them differently.

Cleanup models checked the same day and not added. The cleanup prompt relies on LLM.swift reusing llama.cpp's KV cache between calls ([AGENTS.md](../AGENTS.md)), so only plain attention architectures qualify:

- **Gemma 4 E2B** (`general.architecture` = `gemma4`, Apache-2.0): the pinned llama.cpp knows the architecture, but its GGUF header declares sliding-window attention, KV layers shared across the stack, and per-layer input embeddings. A suffix-trimmed cache is not safe once a call has run past the window, so it was not measured. The Q4_0 file is also 2.8 GB, the size of Ministral 3 3B.
- **LFM2.5 1.2B** (`lfm2`): a hybrid of short convolutions and attention, already refused by `GGUFMetadata.hybridArchitectures`, and under the LFM 1.0 licence rather than an open one.

## Smaller downloads

Whisper Small (Compact) and Parakeet Redux were added on 2026-11-23 for their download size, and checked against the model each would replace with the accuracy harness on synthetic `say` speech built like the set above: 12 English sentences in three voices (Samantha, Daniel, Eddy) and 8 sentences in two voices each for Spanish, German and French, plus `scripts/measure-model-ram.sh` on a 100 s English clip with the debug CLI. M1 Pro, 16 GB, macOS 27.

| Language | Model | WER (errors / words) | Warm decode per clip |
|---|---|---|---|
| English | Whisper Small | 1.8 % (9 / 501) | 0.45 s |
| English | Whisper Small (Compact) | 2.2 % (11 / 501) | 0.60 s |
| English | Parakeet v3 | 0.4 % (2 / 501) | 0.10 s |
| English | Parakeet Redux | 0.8 % (4 / 501) | 0.23 s |
| Spanish | Parakeet v3 | 2.2 % (4 / 186) | 0.09 s |
| Spanish | Parakeet Redux | 1.6 % (3 / 186) | 0.14 s |
| German | Parakeet v3 | 2.4 % (4 / 164) | 0.09 s |
| German | Parakeet Redux | 5.5 % (9 / 164) | 0.14 s |
| French | Parakeet v3 | 9.0 % (17 / 190) | 0.09 s |
| French | Parakeet Redux | 9.5 % (18 / 190) | 0.14 s |

| Model | First load (compiles) | Every later load |
|---|---|---|
| Whisper Small (Compact) | 42 s; 0.18 GB in the app + 0.08 GB compiler, 0.63 GB wired | 11 s; 0.14 GB in the app + 0.53 GB wired |
| Parakeet Redux | 610 s; 2.46 GB in the app + 2.31 GB compiler | 27 s; 2.46 GB in the app + 1.37 GB wired |

The load times are the CLI's whole run, including decoding the 100 s clip. The harness's own load timing agrees: Redux took 24–25 s to load from CoreML's cache in every language run, against 0.2–0.3 s for v3.

- **Whisper Small (Compact)** is a disk and memory trade: 270 MB less to download and about 0.67 GB at peak, in line with the palettized-Whisper estimate (1.0 GB), for two more errors in 501 words and decoding a third slower. It is not suggested anywhere; anyone short on disk can pick it.
- **Parakeet Redux** is worse than v3 on everything but the download. It was less accurate in English and German (and level in Spanish and French), slower to decode, and slower to load. Its 2-bit encoder is unpacked when it loads, so it needs about five times v3's memory. Its memory estimates are set by hand to 5 GB for later loads (`ModelRAMFit.handSetGB`) and 6 GB for the first load (`ModelRAMFit.handSetFirstLoadGB`), instead of the 0.5 GB its download size implied. It stays selectable but is never suggested.

German number words count against Redux: it wrote "20 Minuten" where the reference says "zwanzig", which the WER's number folding only handles in English. That is 2 of its 9 German errors; the rest are misheard words ("Stück" for "Stock", "Fru grandet" for "Flug landet").

## Retired in December 2026

A review of the catalog on 2026-12-02 hid the models that another entry now covers at the same size or less. Nothing is removed: a retired model keeps loading for anyone who has it selected, its download stays under Settings › Models › On this Mac, where it can still be switched back to, until they remove it, and the CLI still accepts its id (`--list-models` marks it `"legacy": true`). Its row names the model that replaces it.

| Retired | Replaced by | Why |
|---|---|---|
| Parakeet v2 | Parakeet Unified | Level on accuracy ([Superseded models](#superseded-models)); Unified adds punctuation, capitals and digits |
| Parakeet Redux | Parakeet v3 | Less accurate than v3, about 3.8 GB of memory once loaded, and slow to load ([Smaller downloads](#smaller-downloads)) |
| Distil Large v3 (Compact), Distil Large v3 Turbo | Parakeet Unified (English); Large v3 Turbo (Compact) for Whisper | English-only at the size of the multilingual Turbo build. Not measured in VocaMac |
| Large v3 Latest (Compact), Large v3 Latest | Large v3 Turbo (Compact) | WhisperKit's `v20240930` builds are OpenAI's Large v3 Turbo checkpoint (released 2024-09-30), as is Large v3 Turbo (Compact); they were labelled "Best" in error. The new **Large v3 (Compact)** is the original Large v3 |
| SenseVoice (ONNX) | SenseVoice Neural Engine | The same model, measured below |
| GigaAM v3 | GigaAM v4 | Measured below |

Measured with the accuracy harness ([ACCURACY.md](ACCURACY.md)) on synthetic `say` speech: 8 sentences each in Russian (Milena), Chinese (Tingting) and Japanese (Kyoko). M1 Pro, 16 GB, macOS 27. Chinese and Japanese are scored by character error rate.

| Language | Model | Error rate (errors / units) | Warm decode per clip |
|---|---|---|---|
| Russian | GigaAM v3 | 0.0 % WER (0 / 59) | 0.16 s |
| Russian | GigaAM v4 | 0.0 % WER (0 / 59) | 0.14 s |
| Chinese | SenseVoice (ONNX) | 2.0 % CER (2 / 100) | 0.43 s |
| Chinese | SenseVoice Neural Engine | 2.0 % CER (2 / 100) | 0.04 s |
| Japanese | SenseVoice (ONNX) | 3.1 % CER (4 / 128) | 0.12 s |
| Japanese | SenseVoice Neural Engine | 2.3 % CER (3 / 128) | 0.05 s |

The new models were also run on the English set (12 sentences in Samantha, Daniel and Eddy, 456 words):

| Model | WER (errors / words) | Warm decode per clip |
|---|---|---|
| GigaAM v4 | 0.2 % (1 / 456) | 0.17 s |
| Whisper Large v3 Turbo (Compact) | 0.2 % (1 / 456) | 0.89 s |
| Whisper Large v3 (Compact) | 0.0 % (0 / 456) | 2.50 s |

Whisper Large v3 (Compact) needed 1.78 GB once loaded (0.34 GB in the app plus 1.43 GB wired) and 5 s to load from CoreML's cache; its first load compiled for 76 s. Both are within the app's palettized-Whisper estimates (2.1 GB loaded, 3.5 GB first load), so no hand-set value was needed. It is nearly three times slower than Turbo, so it is offered but never suggested.

Both SenseVoice builds made the same Chinese errors (的 for 得, and 7 for 七, which the scorer does not fold). GigaAM v4 was trained on Russian and English together; the Russian set is too easy to separate the two versions, so the switch rests on equal accuracy here, faster decoding, English support and Sber's reported gains ([GigaAM](https://github.com/salute-developers/GigaAM)).

### Added in late December 2026, not yet measured

Two models were added on 2026-12-21 from their publishers' numbers. Neither has been run on VocaMac's accuracy harness yet, so both are offered in the picker but never suggested, and neither replaces anything.

- **Cohere Transcribe 2.0 Nano** (FluidAudio 0.18.8, `q8`: INT8 encoder and decoder, without the 51 MB word-timestamp head). Cohere reports 5.77 % average WER on the Open ASR Leaderboard's nine English sets against 6.72 % for Cohere Transcribe 03-2026, and 4.51 against 5.33 on 14 FLEURS languages. It decodes verbatim (fillers kept, for VocaMac's own rules and cleanup). With the language set to Automatic or a language it does not speak, it detects the language, which Cohere says is less reliable on clips under 4 s. VocaMac runs its encoder on the Neural Engine and its decoder on the CPU: on an M1 Pro a 17.7 s clip takes 0.47 s (38× real time) that way against 0.75 s with both on the Neural Engine, with the same text (FluidInference reports 64–85× on an M5 Pro). Unmeasured: its memory on a Mac.
- **Rumble-2-Flash** (sherpa-onnx 2.0.4, int8). A [TypeWhisper benchmark](https://github.com/TypeWhisper/typewhisper-benchmark/pull/26) on an M5 Pro measured 6.8 % mean WER against Qwen3 ASR 0.6B's 10.1 % over 38 suites, about 1.5× faster; that run used MLX builds, not this ONNX export. Its memory estimate comes from the sherpa-onnx fit (about 1.9 GB), not a measurement.

### Looked at and not added

- **Phonon-2.5** (Fermion Research's 3-bit re-training of Parakeet v3, supported by FluidAudio): on 36 English and 16 German clips it made 4 and 1 errors against v3's 0 and 0, decoded about a third slower, and needed about 4.1 GB at peak on a 150 s clip (1.17 GB in the app plus 2.96 GB wired, `scripts/measure-model-ram.sh --warm`) against v3's 0.53 GB. Its 3-bit encoder runs on the GPU and is unpacked when it loads, as Redux's was.
- **Fluid Speech Pro** (FluidVoice Labs, built on Parakeet Ultra, CC BY 4.0): reported first on the Open ASR Leaderboard's English average in late November 2026, but upstream FluidAudio (0.18.5) cannot load it. Its Core ML export names its joint `JointDecision` rather than v3's `JointDecisionv3`, and the model card points at a fork. Revisit when FluidAudio supports it.
- **Parakeet TDT Japanese**: FluidAudio supports it, but SenseVoice Neural Engine already covers Japanese well on the set above.
- **Qwen3-ASR 1.7B, Moonshine v2 non-English builds**: Qwen3-ASR 1.7B has no sherpa-onnx release export, and [Moonshine's README](https://github.com/moonshine-ai/moonshine) keeps its non-English offline models under the non-commercial Moonshine Community License.

## Custom Endpoint (optional, remote)

Select Custom Endpoint to upload each recording as a WAV file to a Whisper-compatible server you host (OpenAI audio API or whisper.cpp). This is opt-in and off by default. It is distinct from VocaGateway.

## Why the Whisper engine uses WhisperKit

The Whisper path uses [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) instead of raw whisper.cpp because:

| | WhisperKit | whisper.cpp |
|---|-----------|-------------|
| **Language** | Pure Swift (native) | C++ (requires bridging) |
| **Apple Silicon** | CoreML + Neural Engine | Metal only |
| **SPM Integration** | One-line dependency | Complex vendoring |
| **Model Format** | CoreML (optimized per device) | GGML (generic) |
| **Streaming** | First-class async/await | Manual threading |
| **Quality** | Same OpenAI Whisper models | Same OpenAI Whisper models |
| **Maintenance** | Argmax Inc. (commercial) | Community |

Same accuracy, dramatically better Apple platform integration.

