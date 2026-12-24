---
title: "Smart model selection"
seoTitle: "Pick the Right Whisper Model for Your Mac | VocaMac"
subtitle: "VocaMac reads your Apple Silicon hardware and helps you choose a Whisper model that fits its memory and accuracy trade-offs."
description: "VocaMac checks your Apple Silicon Mac's memory and suggests a Whisper model that fits, from Tiny to Large v3. You keep the final choice and every download."
keywords: "whisper model selection, auto detect hardware macOS, apple silicon whisper, coreml speech model, best whisper model mac, RAM based model recommendation"
icon: "🧠"
related: ["speech-engines", "apple-silicon-native", "languages"]
---

## A recommendation, not a lock-in

VocaMac can inspect the Mac's Apple Silicon hardware and available memory to recommend a practical model. You can keep that recommendation, choose another model, or switch later from Settings.

> **Note:** The stable release is an Apple Silicon build. Intel Macs are not supported.

## The stable model catalog

![VocaMac Settings showing the Speech Model page](/screenshots/settings-models.webp)

The stable release includes Tiny, Base, Small and Small (Compact), Large v3 Turbo (Compact), and Large v3 (Compact). Their approximate download sizes range from 77 MB to 948 MB. VocaMac shows the local model state and resource guidance in Settings.

Start with Small on an 8 GB Mac if you want a balanced default. Choose Tiny or Base for a smaller download and lower memory use. Choose Large v3 Turbo (Compact) when accuracy matters and your Mac has the headroom. Large v3 (Compact) is the original Large v3: it can translate to English, which Turbo cannot, but it is slower and needs more memory.

Whisper is not the only choice. v1.4.0 also offers Parakeet and Nemotron on the Neural Engine, Apple Speech (macOS 26 and later), and specialized ONNX models, including Cohere Transcribe and Rumble-2-Flash. During setup, VocaMac suggests a model from the languages you speak and your Mac's memory: Parakeet Unified for English (Parakeet 110M where it doesn't fit), GigaAM v4 for Russian, SenseVoice for Chinese, Japanese, or Korean, Parakeet v3 for its other European languages, and Whisper Small for other languages or a mix.

## Download, verify, switch

The first use of a model can download its files from the documented WhisperKit model repository. VocaMac caches the model locally, verifies the downloaded assets, and uses the selected model for later recordings. You can keep more than one model and delete downloaded models you no longer need from Settings.

The model choice affects speed, memory, and accuracy. Local engines keep transcription on-device after the selected model is available. Selecting Custom Endpoint uploads each recording to the server you configured.

## CoreML on Apple Silicon

WhisperKit supplies the CoreML model path used by the stable release. For local engines, VocaMac coordinates the model on your Mac instead of sending audio to a hosted speech API. Custom Endpoint is a separate, opt-in engine and is the exception. Actual speed varies by chip, memory pressure, recording length, and model size, so the site avoids unsupported benchmark promises.
