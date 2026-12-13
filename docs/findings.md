# Research notes · 2026-12-12

## Behavioral boundary

[Dictation modes](https://spokenly.app/docs/modes) demonstrate a useful distinction between speech recognition and a subsequent text operation. [Local cleanup](https://spokenly.app/docs/local-model-cleanup) is a separate on-device feature, outside the BYOK scope. Yapperly implements its own user experience and instructions. The authoring assistant previously investigated another client, so this is an independent implementation from documented interfaces, without formal personnel isolation.

## Findings that drive the design

Direct Google experiments using generated speech established that both dedicated Live models return a setup acknowledgement and transcript over WebSocket. The same IDs receive HTTP 400 from Interactions. The recorded-audio model succeeds there. A conversational Live model accepted audio-output setup, which does not establish transcription-only compatibility.

- [Live transcription](https://aistudio.google.com/docs/live-api/live-transcribe) uses prefixed resources, 16 kHz PCM and text output. Interim results are provisional. Smart transcription returns a cumulative replacement.
- [Recorded audio](https://aistudio.google.com/docs/transcribe) uses Interactions. Support nested response steps and avoid storing the interaction.
- [OpenAI audio](https://platform.openai.com/docs/guides/speech-to-text) accepts multipart audio. Compatible servers vary in authentication, model names and response formats.

## Testing silence

A second live check through the new Swift client confirmed that Gemini Live acknowledges setup without audio. On 12 December, a one-second silent WAV sent to Gemini Transcribe 1 returned HTTP 200 and `status: completed` without a steps array. A successful connection check can therefore have no words. A real dictation still requires nonblank text before cleanup or insertion.

Google cleanup uses the [OpenAI-compatible chat endpoint](https://aistudio.google.com/docs/openai) with the Google credential. This is distinct from the user-configured compatible server and its separately scoped credential.

## iPhone keyboard setup

The host requests its Settings page with [UIApplication.openSettingsURLString](https://developer.apple.com/documentation/uikit/uiapplication/opensettingsurlstring). It cannot set the keyboard switches. On a fresh iOS 26.5 simulator we saw the main Settings list before the first microphone request, even with a Settings bundle. Apps → Yapperly → Keyboards exposed the extension switch. Turning on Yapperly revealed Allow Full Access directly below it. Keep this fallback in the guide. The extension can check its own Full Access state. The main app remembers whether someone started a keyboard session, which does not prove access was granted.

## Speech providers and keyboard behavior

- [OpenAI Live](https://developers.openai.com/api/docs/guides/realtime-transcription) uses a transcription session, mono 24 kHz PCM, incremental deltas and a manual commit. [Recorded speech](https://developers.openai.com/api/docs/guides/speech-to-text) uses multipart WAV. The built-in OpenAI key shares the original default compatible endpoint account.
- [xAI speech](https://docs.grok.com/developers/model-capabilities/audio/speech-to-text) uses the same model on REST and WebSocket STT. Audio is binary on the socket. The generic model listing may omit speech, so a recommendation is not evidence of project access.
- [Deepgram prerecorded audio](https://developers.deepgram.com/docs/pre-recorded-audio) uses raw WAV. [Live](https://developers.deepgram.com/docs/getting-started-with-live-streaming-audio) uses binary linear PCM. The [public catalog](https://developers.deepgram.com/guides/fundamentals/model-metadata) includes separate streaming and batch capability flags. It receives no credential.
- Model discovery is opt-in. Google pages are followed for both modes. ID filtering is a discovery aid only. A manual entry never changes protocols.
- [Spokenly’s published Mac shortcut](https://spokenly.dev/) is Right Command. Yapperly uses local and global modifier events and discards unrelated key presses without inspecting typed characters. The alternative registered hotkeys use Carbon press and release events.

## Model browser 0.3.1

The original Gemini discovery code removed every ID without a transcription substring before the UI could search it. The new browser keeps a separate list of every returned model ID and uses capability metadata to build the Compatible list. Google’s [model metadata](https://ai.google.dev/api/models) can identify a bidirectional endpoint without guaranteeing the session accepts a transcription-only setup. A catalog lookup with the Swift client confirmed that Gemini 4 Live appeared in the Live-capable results with a warning. This check used no audio and did not test a conversational session.

## Source behavior 0.4

- Keyboard insertion is a one-time handoff. Previews are scoped to the same handoff identifier so changing one session cannot remove a newer session's preview.
- Failed batch audio is retained in memory for five minutes and may be retried only with the original route and settings. Explicit cancellation invalidates the recording flow; background execution expiration attempts to preserve captured audio for this retry path.
- Local Apple Speech requests require on-device recognition. If the OS lacks an available on-device recognizer for the locale, the operation fails clearly instead of changing the privacy boundary.
- MCP input is read in bounded chunks and rejects oversized lines; malformed stored writing settings fall back to defaults. The MCP tool remains local and applies deterministic writing rules to input provided to the process.
- A failed preference transaction restores prior settings and credentials where possible. Mac shortcut replacement is registered before the previous global shortcut is removed.

### Checkpoint follow-up

- The MCP server could block on a short request until its caller closed stdin. The regression test leaves the pipe open and waits for a ping reply. The CLI now reads bounded chunks as they arrive and collects apply input through EOF or the first byte over the limit.
- Build 5 returned immediately on direct insertion failure, so the optional Mac paste path was unreachable. The build 11 changes below supersede the earlier review-only behavior.
- Nearby messages are capped at 1,000,000 encoded bytes. A recording contains at most 19,200,000 bytes of 16 kHz mono PCM in complete 16-bit samples. The sender and receiver enforce the bounds. A later pairing cannot inherit an unfinished microphone transfer.
- An expired iOS background task can interrupt only its own finishing take. Apple Speech checks include the separately enabled cleanup provider, which receives a sample sentence during an explicit connection test.

## Voice keyboard, build 6

[Apple’s keyboard guide](https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard) does not promise microphone access in extensions. [WebKit’s media permission delegate](https://developer.apple.com/documentation/webkit/wkuidelegate/webview(_:requestmediacapturepermissionfor:initiatedbyframe:type:decisionhandler:)) controls individual web origins. Availability in a keyboard must be tested on each supported iOS release.

[Hex capture](https://github.com/anomalyco/hex/blob/dev/ios/HEXKeyboard/KeyboardWebCapture.swift) and [local recognition](https://github.com/anomalyco/hex/blob/dev/ios/HEXKeyboard/KeyboardLocalDictation.swift) demonstrate WebKit capture with local speech on iOS 26. [Hex’s other mode](https://github.com/anomalyco/hex/blob/dev/ios/docs/dictation.md) keeps a microphone session running in the host. [Spokenly](https://spokenly.app/docs/ios/keyboard) documents a voice layout whose keyboard communicates with the containing app for recording and transcription.

Yapperly creates a transient local page only after a tap, restricts microphone access to that page and sends PCM to the native extension. The page cannot load network resources. Apple SpeechAnalyzer processes audio in memory. The host can prepare language assets and shares the language identifier and microphone authorization status for this path. There is no idle microphone session. Existing provider recordings use a separate App Group handoff.

## Keyboard startup, build 7

Build 6 stopped immediately in a simulated temporary [mute event](https://developer.mozilla.org/en-US/docs/Web/API/MediaStreamTrack/mute_event). The synthetic track now resumes delivery after unmuting. Track end still stops the take. A keyboard already running during app setup can also have stale local permission state, as observed in [Hex’s capture flow](https://github.com/anomalyco/hex/blob/dev/ios/HEXKeyboard/KeyboardLocalDictation.swift). The app refreshes its permission flag on activation and after a microphone request. The local page still needs system authorization. Neither failure has been confirmed as the cause of the reported physical-device stop.

## Keyboard status, build 8

Build 7 cleared the visible message when the keyboard disappeared. A brief message alone cannot distinguish a normal startup label from an error or extension exit. The keyboard now writes one status code to the App Group before checking language support, opening the microphone, receiving audio and transcribing. A known failure replaces the step. After a restart the last step identifies where progress stopped without claiming a particular cause.

## Cloud keyboard, build 9

The build 8 preparation message came from the Apple asset check before capture. Cloud takes now skip that check entirely. The speech route and key travel together in one unlocked, device-only Keychain item scoped to the existing [App Group access group](https://developer.apple.com/documentation/security/ksecattraccessgroup). Shared preferences contain a route identifier and random revision for selection. The keyboard does not read the key to render the idle state.

[Gemini Live](https://aistudio.google.com/docs/live-api/live-transcribe) and [batch](https://aistudio.google.com/docs/transcribe) take language codes. Supported [OpenAI speech models](https://developers.openai.com/api/docs/guides/speech-to-text) and [Deepgram Nova-3](https://developers.deepgram.com/changelog/2026/10/23) use their respective multilingual hints. Tests inspect synthetic requests and responses. Recognition quality with real code switching requires a provider and microphone test.

## Live keyboard, build 10

Build 9 discarded the transport’s transcript callbacks. A simulated Live session delivered no preview for three updates until the keyboard forwarded the callback. The extension now consumes the latest complete snapshot, with a rolling preview bounded to 256 characters. Final delivery still comes from the transport’s finish result. Preview timing depends on when the provider emits interim text.

The model picker reads public labels and a revision from shared preferences. Exact destinations and credentials stay in Keychain. The app publishes the active provider’s Live and Batch profiles where supported. Other saved routes require opt-in. A switch rotates the keyboard revision without changing the app’s provider. Opening the app once after upgrading publishes the new profile format.

## Mac delivery and Live preview, build 11

The old Mac shortcut could finish without any delivery path when there was no frontmost external app. A changed or protected element led to review only. A successful [Accessibility write](https://developer.apple.com/documentation/applicationservices/1460434-axuielementsetattributevalue) or a posted paste event alone was insufficient evidence that the editor had applied the change.

The Mac now compares the focused element, selection and character count before an edit. It checks the resulting cursor or length and, where supported, the [string at the inserted range](https://developer.apple.com/documentation/applicationservices/kaxstringforrangeparameterizedattribute). The range uses UTF-16 offsets. These checks are local and do not collect the entire document. A timed-out or unconfirmed write may still land, so it cannot trigger a second insertion. In that case the panel asks the user to check before pasting.

The clipboard fallback checks the written text and [pasteboard change count](https://developer.apple.com/documentation/appkit/nspasteboard/changecount). A later copy wins. When a previous item advertises a format it cannot supply, other readable representations still survive a confirmed paste. From [macOS 15.4](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-86972) onward, Yapperly skips reading previous contents if [programmatic access](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.enum) could prompt or be denied. The panel reports when a confirmed paste leaves the transcript on the clipboard.

The old panel used a fixed height and only the provisional part of each update. A provider publishing committed words without a draft left it blank. The panel and iOS keyboard now use the same trailing 256-character window and join revised partial text with the committed prefix. The Mac panel grows upward and retains the latest lines while finishing. Timing depends on the provider's updates. The Mac model menu uses local Keychain presence checks and the saved model for each speech route. Choosing a route changes the Mac selection only.

## Microphone feedback, build 12

The recording screens used to update levels only after opening a Live session. The native microphone now reports each converted frame’s RMS independently of transport progress. The direct keyboard measures its incoming signed 16-bit mono frames before sending them to a provider. The same renderer draws 72 recent levels on both platforms. A quiet baseline represents silence. The display reflects input energy, including environmental noise, and cannot establish that the provider recognized speech. The meter keeps no audio samples and writes no levels to shared storage.

## TestFlight validation, build 13

App Store Connect rejected build 12 during processing with error 90626 because a Siri action description named iPhone and iPad. Build 13 keeps the same action and describes only how to start and finish it. Local archive success alone did not catch this restriction.

### Electron cursor delivery

T3 Code Nightly exposes a focused AXTextArea with writable AXSelectedText, a selection range and a character count. That capability alone does not establish that an edit reaches the editor. An acknowledged write suppresses the paste fallback to prevent duplicates. To avoid relying on that write, prefer one paste for eligible fields in apps bundling Electron Framework.framework. This is a compatibility heuristic. The observed attributes do not prove which step failed in a particular take.

A controlled blank-composer test in T3 Code Nightly reproduced the failure. AXSelectedText returned success without changing the field. A targeted ⌘V inserted the exact 12-unit sample and moved the caret from 0 to 12, while the character count went from 1 to 12. The empty editor therefore reported one extra unit. Confirmation accepts this discrepancy only with exact range and caret evidence.

Rapid Mac shortcut toggles can reach finalization with zero microphone frames. Previously that could produce an empty batch error or a Live finalization timeout. A rolling waveform alone cannot rule out speech earlier in a take, so retain one signal flag until stop. A preview overrides the shortcut discard heuristic.

The old microphone loop forwarded every frame and opened Live before any signal. A local energy threshold can suppress digital silence but cannot distinguish room noise or a recording chime from speech. Live still adds up to 400 ms of final padding after an active take for providers that rely on endpointing, while OpenAI Live commits manually without appending extra silent frames. Long periods without writes may be subject to provider idle limits. [Spokenly release notes](https://spokenly.app/releases/macos) mention optional VAD trimming without specifying per-provider behavior. [Gemini pricing](https://ai.google.dev/gemini-api/docs/pricing/) separates input audio from output text.

## Mac performance and memory architecture

To reduce launch latency, idle memory footprint, and per-frame audio overhead on macOS while keeping iOS behavior intact:

- **Pure AppKit Mac UI:** The Mac app, Studio window, preferences, sheets, and capture panel are implemented directly in AppKit and CoreGraphics without SwiftUI, `DesignLibrary`, `CoreAutoLayout`, or a Mac `Assets.car` catalog. Windows and layers use explicit `.sRGB` color spaces (`window.colorSpace = .sRGB`) to avoid ColorSync LUT conversions, `LeanStatusButtonCell` draws the menu bar icon directly in the status bar color space, `NSTextView`/TextKit creation is deferred until a transcript is edited or displayed, and launch starts in `.accessory` policy before promoting interactive sessions to `.regular`.
- **Lazy `YapperlyMacExtras.bundle`:** `ScreenCaptureKit` (meeting capture), `MultipeerConnectivity` (nearby transfer), `Speech` (local on-device recognition), and `AVFoundation` playback/media decoding (`AVAudioPlayer`, `AVAssetReader`) are packaged in an embedded `YapperlyMacExtras.bundle` loaded on demand from `Contents/PlugIns`, keeping those frameworks and initial disk/Keychain/TakeLibrary reads off the launch path.
- **AudioQueue capture and system chimes:** macOS microphone capture uses Core Audio `AudioQueue` configured directly for 16 kHz mono 16-bit PCM with a CoreGraphics waveform renderer, avoiding `AVAudioEngine` graph overhead. Dictation feedback chimes use cached `SystemSoundID` handles via `AudioServicesPlaySystemSound`.
- **Event-driven Live finalization and single-allocation wire encoding:** `StreamSession`, `OpenAILive`, and `OtherLive` replace polling loops with `CheckedContinuation` waiters for immediate finalization wakeup and frame outbound audio directly into JSON strings. `Wire.wav`, `Wire.recording`, and multipart upload builders compute exact output sizes and encode base64/WAV payloads in a single buffer allocation without intermediate copies or JSON scanning.
- **Audio DSP and batched AX cursor delivery:** `MicrophoneHistory.rms` computes sample energy with `SIMD8<Float>` vectors and `PauseFilter` uses a fixed 6,400-byte circular ring buffer (200 ms pre-roll) that accepts precomputed RMS values; `Resampler` reuses scratch buffers and `WritingRules` is `Sendable`. `MacTarget` batches Accessibility reads through `AXUIElementCopyMultipleAttributeValues` and passes paste-context confirmation state through `CursorDestination` and `Delivery`.

## iOS / iPadOS performance and OpenAI payload optimization

- **OpenAI batch compression and cost:** [OpenAI’s transcription endpoint](https://platform.openai.com/docs/guides/speech-to-text) accepts `m4a` (`audio/mp4`) and bills by audio duration. Encoding 16 kHz mono PCM in memory via `AudioToolbox` (24 kbps AAC-LC in M4A) reduces transmitted batch bytes by ~88–90% compared to raw WAV with zero temporary files, falling back to WAV when container overhead exceeds PCM. Filtering quiet pauses before upload on iOS app and keyboard cloud takes reduces both billed audio duration/tokens and transmitted bytes, and prevents silent takes from opening unnecessary uploads or timing out.
- **Live latency and framing:** `OpenAILive`, `OtherLive`, and `StreamSession` replaced fixed 40–50 ms polling loops in `finish()` with event-driven continuations (and immediate return on Gemini `turnComplete`). `OpenAILive` skips redundant 400 ms trailing zero-padding before `input_audio_buffer.commit`, writes direct JSON framing without `JSONSerialization`, and upsamples 16 kHz to 24 kHz in a single pre-allocated output buffer. On iOS app and keyboard Live takes, the WebSocket handshake overlaps with `AVAudioSession`/`AVAudioEngine` or `WKWebView` capture startup rather than running sequentially after the first audio frame.
- **App and keyboard launch and memory:** `Recorder` defers Keychain profile publication off the main thread using a keyboard-only settings signature and skips synchronous Keychain IPC on cold launch after onboarding. `Bridge` caches the App Group `UserDefaults` suite, container URL, and decoded `KeyboardMenu`, and posts zero-payload Darwin notifications so App Group handoffs wake immediately without aggressive polling. `KeyboardController` lazily creates its live preview `UITextView` (deferring TextKit 2) and model picker views, filters cloud batch frames before storing them in `KeyboardTake`, and reuses JS capture buffers in `VoiceCapture`. `Wire` builds WAV, multipart, and Gemini JSON payloads in pre-allocated buffers without intermediate multi-copy concatenations, and multi-segment cloud batch uploads run with bounded concurrency (up to 3 segments in flight).

## Custom vocabulary, replacements and per-model instructions

Documented provider interfaces for speech biasing, vocabulary hints and model-specific guidance vary by transport and model family:

- **OpenAI Speech-to-Text (`POST /v1/audio/transcriptions`) and Realtime Transcription (`wss://api.openai.com/v1/realtime?intent=transcription`):** Accept a free-form `prompt` string (multipart `prompt` field for batch and custom OpenAI-compatible endpoints; `session.audio.input.transcription.prompt` in Realtime `session.update`). `whisper-1` considers only the final **224 tokens** of `prompt`, so Yapperly bounds Whisper prompts to 800 characters and newer GPT transcription models to 1,600 characters without slicing terms mid-word. `gpt-4o-transcribe-diarize` rejects `prompt`, so models containing `diarize` omit it.
- **Google Gemini Batch (`POST /v1beta/interactions`) and Live (`BidiGenerateContent`):** Dedicated transcription models accept a list of custom terms—`generation_config.transcription_config.custom_vocabulary` in Interactions batch requests and `setup.inputAudioTranscription.customVocabulary` in Live setup messages—capped at **1,000 terms** per request (deduplicated case-insensitively). Dedicated Gemini speech models do not take free-form speech prompt instructions; per-model cleanup instructions still apply to Gemini cleanup models when cleanup is enabled.
- **Deepgram Prerecorded (`POST /v1/listen`) and Live (`wss://api.deepgram.com/v1/listen`):** `nova-3` models use repeatable `keyterm` query parameters (supporting multi-word phrases without `:weight` intensifiers) with a **500-token** limit; Yapperly caps Nova-3 requests at 100 terms, an estimated 400 tokens, and 1,500 query characters. Legacy `nova-2`/`nova`/`enhanced`/`base` models use repeatable single-word `keywords` query parameters (skipping phrases containing spaces or `:`), capped at 100 terms and 1,500 characters. Other Deepgram models omit vocabulary query parameters to avoid HTTP 400 rejections.
- **xAI Grok Speech-to-Text (`POST /v1/stt` and `wss://api.x.ai/v1/stt`):** Accepts repeatable `keyterm` values (multipart `keyterm` fields on REST and `keyterm` query parameters on WebSocket), capped at **100 terms** and **50 characters per term**.
- **Apple On-device Speech:** `SFSpeechAudioBufferRecognitionRequest.contextualStrings` (macOS and iOS app) and iOS 26 `SpeechAnalyzer` `AnalysisContext.contextualStrings[.general]` (voice keyboard) accept up to **100 terms** on device without network traffic.
- **Cleanup chat completions (`chat/completions`):** When cleanup is already enabled by the user, `StudioStyle.configured(_:for:)` appends any matching per-model `.cleanup` instruction and a bounded `Preferred spellings` list (up to 200 terms / 2,000 characters) to the system message. Disabling cleanup or choosing an empty-instruction preset (`Verbatim`) skips cleanup completely while keeping speech vocabulary hints and local `WritingRules` active.
- **Dictionary and replacement integration:** `StudioStyle.spellingTerms` combines explicit dictionary entries (`vocabularyTerms`) with concise non-empty replacement targets (≤ 50 characters) from `WritingRules` so spelling hints guide speech recognition before local deterministic replacements run. On iOS 26+, `KeyboardProvider` carries speech hints, per-model speech instructions, and local replacement rules inside the device-only Keychain payload without exposing cleanup instructions or enabling cleanup in the keyboard.
