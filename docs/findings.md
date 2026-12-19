# Research notes · 2026-12-12

## Behavioral boundary

[Dictation modes](https://spokenly.app/docs/modes) demonstrate a useful distinction between speech recognition and a subsequent text operation. [Local cleanup](https://spokenly.app/docs/local-model-cleanup) is a separate on-device feature, outside the BYOK scope. Yapperly implements its own user experience and instructions. The authoring assistant previously investigated another client, so this is an independent implementation from documented interfaces, without formal personnel isolation.

## Findings that drive the design

Direct Google experiments using generated speech established that both dedicated Live models return a setup acknowledgement and transcript over WebSocket. The same IDs receive HTTP 400 from Interactions. The recorded-audio model succeeds there. A conversational Live model accepted audio-output setup, which does not establish transcription-only compatibility.

- [Live transcription](https://aistudio.google.com/docs/live-api/live-transcribe) uses prefixed resources, 16 kHz PCM and text output. Interim results are provisional. Smart transcription returns a cumulative replacement.
- [Recorded audio](https://aistudio.google.com/docs/transcribe) uses Interactions. Support nested response steps and avoid storing the interaction. It defaults to verbatim transcription, while Yapperly asks Live for smart transcription. Batch takes therefore kept fillers and skipped spoken formatting that Live applied. Send `mode: "smart"` in `transcription_config` for batch too. Each batch segment is cleaned independently. This request shape follows the documented REST example. A build with it returned formatted batch takes from the service.
- [OpenAI audio](https://platform.openai.com/docs/guides/speech-to-text) accepts multipart audio. Compatible servers vary in authentication, model names and response formats.

## Testing silence

A second live check through the new Swift client confirmed that Gemini Live acknowledges setup without audio. On 12 December, a one-second silent WAV sent to Gemini Transcribe 1 returned HTTP 200 and `status: completed` without a steps array. A successful connection check can therefore have no words. A real dictation still requires nonblank text before cleanup or insertion.

Google cleanup uses the [OpenAI-compatible chat endpoint](https://aistudio.google.com/docs/openai) with the Google credential. This is distinct from the user-configured compatible server and its separately scoped credential.

## iPhone keyboard setup

The host requests its Settings page with [UIApplication.openSettingsURLString](https://developer.apple.com/documentation/uikit/uiapplication/opensettingsurlstring). It cannot set the keyboard switches. On a fresh iOS 26.5 simulator we saw the main Settings list before the first microphone request, even with a Settings bundle. Apps → Yapperly → Keyboards exposed the extension switch. Turning on Yapperly revealed Allow Full Access directly below it. Keep this fallback in the guide. On a fresh CI simulator, Search Apps returned “No Results” for Yapperly. The onboarding test now browses the unfiltered Apps list and reopens Settings once if necessary. It still checks the QA keyboard switch and Allow Full Access on the disposable simulator. The extension can check its own Full Access state. The main app remembers whether someone started a keyboard session, which does not prove access was granted.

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

Signal reported eight UTF-16 units and a caret at seven in an empty composer. Typing four characters moved the caret to four and reduced the count to four. Clearing the field restored the original values. Read back only the transcript-length range ending at the resulting caret. An exact match after a state change works even when the original offset was inside a placeholder or the draft contains other text.

### Web view cursor delivery

Microsoft Teams on macOS 27.2 is a native host around WebView2 and bundles no Electron framework, so the Electron heuristic did not apply. Its compose box is a focused AXTextArea below an AXWebArea with writable AXSelectedText. A controlled write returned success immediately and left the selection and character count unchanged a second later. That acknowledged write suppressed the paste fallback, and the take ended as an unconfirmed copy. Prefer one paste for any eligible field below a web area. This also covers browsers, where direct writes were not tested.

The blank Teams compose box reports its 14-character placeholder plus a line break as 15 characters. Placeholder confirmation therefore no longer assumes a single unit. The initial fix required a caret that started at zero, a field holding exactly the inserted text and the caret at its end. A build with both changes then inserted a dictation into the Teams compose box. The character count after that first input was not recorded.

Rapid Mac shortcut toggles can reach finalization with zero microphone frames. Previously that could produce an empty batch error or a Live finalization timeout. A rolling waveform alone cannot rule out speech earlier in a take, so retain one signal flag until stop. A preview overrides the shortcut discard heuristic.

The old microphone loop forwarded every frame and opened Live before any signal. A local energy threshold can suppress digital silence but cannot distinguish room noise or a recording chime from speech. Live still adds up to 400 ms of final padding after an active take for providers that rely on endpointing, while OpenAI Live commits manually without appending extra silent frames. Long periods without writes may be subject to provider idle limits. [Spokenly release notes](https://spokenly.app/releases/macos) mention optional VAD trimming without specifying per-provider behavior. [Gemini pricing](https://ai.google.dev/gemini-api/docs/pricing/) separates input audio from output text.

## Mac performance and memory architecture

To reduce launch latency, idle memory footprint, and per-frame audio overhead on macOS while keeping iOS behavior intact:

- **Pure AppKit Mac UI:** The Mac app, Studio window, preferences, sheets, and capture panel are implemented directly in AppKit and CoreGraphics without SwiftUI, `DesignLibrary`, `CoreAutoLayout`, or a Mac `Assets.car` catalog. Windows and layers use explicit `.sRGB` color spaces (`window.colorSpace = .sRGB`) to avoid ColorSync LUT conversions, `LeanStatusButtonCell` draws the menu bar icon directly in the status bar color space, `NSTextView`/TextKit creation is deferred until a transcript is edited or displayed, and launch starts in `.accessory` policy before promoting interactive sessions to `.regular`.
- **Lazy `YapperlyMacExtras.bundle`:** `ScreenCaptureKit` (meeting capture), `MultipeerConnectivity` (nearby transfer), `Speech` (local on-device recognition), and `AVFoundation` playback/media decoding (`AVAudioPlayer`, `AVAssetReader`) are packaged in an embedded `YapperlyMacExtras.bundle` loaded on demand from `Contents/PlugIns`, keeping those frameworks and initial disk/Keychain/TakeLibrary reads off the launch path.
- **AudioQueue capture and system chimes:** macOS microphone capture uses Core Audio `AudioQueue` configured directly for 16 kHz mono 16-bit PCM with a CoreGraphics waveform renderer, avoiding `AVAudioEngine` graph overhead. Dictation feedback chimes use cached `SystemSoundID` handles via `AudioServicesPlaySystemSound`.
- **Event-driven Live finalization and single-allocation wire encoding:** `StreamSession`, `OpenAILive`, and `OtherLive` replace polling loops with `CheckedContinuation` waiters for immediate finalization wakeup and frame outbound audio directly into JSON strings. `Wire.wav`, `Wire.recording`, and multipart upload builders compute exact output sizes and encode base64/WAV payloads in a single buffer allocation without intermediate copies or JSON scanning.
- **Audio DSP and batched AX cursor delivery:** `MicrophoneHistory.rms` computes sample energy with `SIMD8<Float>` vectors and `PauseFilter` uses a fixed 6,400-byte circular ring buffer (200 ms pre-roll) that accepts precomputed RMS values; `Resampler` reuses scratch buffers and `WritingRules` is `Sendable`. `MacTarget` batches Accessibility reads through `AXUIElementCopyMultipleAttributeValues` and passes paste-context confirmation state through `CursorDestination` and `Delivery`.

## Mac Liquid Glass panel, placement styles, and monochrome songbird · 2026-12-13

- **Adaptive glass:** the floating Mac dictation panel moved off its solid blue gradient to native glass. It uses `NSGlassEffectView` with the `.regular` style on macOS 26+ and an `NSVisualEffectView` with the `.hudWindow` material on macOS 15. The transparent `NSPanel` no longer sets a 24-bit `depthLimit`, which interfered with clean alpha compositing. Foreground colors adapt to Light and Dark appearance. The implementation stays in pure AppKit and CoreGraphics, with no SwiftUI and no `Assets.car`.
- **Capsule waveform:** The original 18-point meter left 12 points unused in the control row. For normalized level `x`, draw `28 × 1.8x / √(1 + 2.24x²)` points before the minimum stroke width. Half scale reaches about 20.2 points instead of 9. Opacity still uses the original level. Capture, silence detection and all other meters keep their existing behavior.
- **Placement styles:** `MacPanelLayout` in `YapperCore` handles four styles: `Bottom panel` (default), `Bottom capsule`, `Notch` and `Top center`. `Notch` reads `NSScreen.safeAreaInsets.top` with `auxiliaryTopLeftArea` and `auxiliaryTopRightArea` to wrap the hardware camera housing. It requires at least 72 pt per wing beside the camera housing (`MacPanelGeometry.minimumNotchWingWidth`) and falls back to a top-center glass panel on external or narrow displays. Bottom anchors expand upward; top and notch anchors expand downward.
- **Monochrome songbird:** the singing songbird vector is drawn directly in CoreGraphics from Yapperly's `docs/bird.svg`. `LeanStatusButtonCell` uses it for the menu bar icon, with a recording dot in the native color space while busy, and `CaptureStripView` shares the same drawing. iOS and iPadOS are unchanged.
- **Menu-bar-only after close:** closing the Studio window returns `NSApp` to the `.accessory` activation policy, so Yapperly stays in the menu bar without keeping a Dock icon, and reopening promotes it back to `.regular`.

## iOS / iPadOS performance and OpenAI payload optimization

- **OpenAI batch compression and cost:** [OpenAI’s transcription endpoint](https://platform.openai.com/docs/guides/speech-to-text) accepts `m4a` (`audio/mp4`) and bills by audio duration. Encoding 16 kHz mono PCM in memory via `AudioToolbox` (24 kbps AAC-LC in M4A) reduces transmitted batch bytes by ~88–90% compared to raw WAV with zero temporary files, falling back to WAV when container overhead exceeds PCM. Filtering quiet pauses before upload on iOS app and keyboard cloud takes reduces both billed audio duration/tokens and transmitted bytes, and prevents silent takes from opening unnecessary uploads or timing out.
- **Live latency and framing:** `OpenAILive`, `OtherLive`, and `StreamSession` replaced fixed 40–50 ms polling loops in `finish()` with event-driven continuations (and immediate return on Gemini `turnComplete`). `OpenAILive` skips redundant 400 ms trailing zero-padding before `input_audio_buffer.commit`, writes direct JSON framing without `JSONSerialization`, and upsamples 16 kHz to 24 kHz in a single pre-allocated output buffer. On iOS app and keyboard Live takes, the WebSocket handshake overlaps with `AVAudioSession`/`AVAudioEngine` or `WKWebView` capture startup rather than running sequentially after the first audio frame.
- **App and keyboard launch and memory:** `Recorder` defers Keychain profile publication off the main thread using a keyboard-only settings signature and skips synchronous Keychain IPC on cold launch after onboarding. `Bridge` caches the App Group `UserDefaults` suite, container URL, and decoded `KeyboardMenu`, and posts zero-payload Darwin notifications so App Group handoffs wake immediately without aggressive polling. `KeyboardController` lazily creates its live preview `UITextView` (deferring TextKit 2) and model picker views, filters cloud batch frames before storing them in `KeyboardTake`, and reuses JS capture buffers in `VoiceCapture`. `Wire` builds WAV, multipart, and Gemini JSON payloads in pre-allocated buffers without intermediate multi-copy concatenations, and multi-segment cloud batch uploads run with bounded concurrency (up to 3 segments in flight).

## iOS / iPadOS keyboard editing keys and compact provider header

Scope: iOS and iPadOS voice keyboard, 2026-12-13. The Mac app already has a hardware keyboard and is unchanged.

- **Layout trade-off:** the dictation control is now a stationary 58 pt primary button (preferred `defaultHigh` height, 52 pt minimum) rather than filling the remaining height. The two-line header is a single-line pill with lightweight template SVG provider marks (Gemini, OpenAI, Grok and Deepgram; about 3.3 KB in `Keyboard/Assets.xcassets`), SF Symbols for Custom and On-device, and `record.circle.fill` (Live) or `square.stack.fill` (Batch). The freed height holds a 44 pt bottom editing row (`,`, `.`, space bar, backspace and return) inside a stationary 256 pt keyboard height (preferred `defaultHigh` constraint), centered at no more than 600 pt on iPad. The stage above the button is 80 pt: a live preview of at most 60 pt, 4 pt spacing and a 16 pt meter.
- **Provider mark provenance:** the four lightweight template SVG provider marks (about 3.3 KB total in `Keyboard/Assets.xcassets`) are normalized to monochrome 24×24 templates. Upstream sources: `lobehub/lobe-icons` (`packages/static-svg/icons/gemini.svg`, `packages/static-svg/icons/openai.svg`, `packages/static-svg/icons/grok.svg`; MIT License, Copyright © LobeHub) and `simple-icons/simple-icons` (`icons/deepgram.svg`; CC0 1.0 Universal). The brand marks remain the property of Google LLC, OpenAI, xAI and Deepgram Inc., and are used solely to identify the user-selected speech provider inside the iOS/iPadOS keyboard. Custom and On-device use SF Symbols `server.rack` and `cpu`.
- **Cursor movement:** `UITextDocumentProxy` exposes only one-dimensional horizontal cursor steps through `adjustTextPosition(byCharacterOffset:)`. Spacebar trackpad scrubbing therefore accumulates horizontal points, with mild velocity scaling above a 250 threshold. `KeyboardTrackpad` in the pure `YapperCore` target resets its residual when direction reverses.
- **Backspace repeat:** `KeyboardRepeatSchedule` is deterministic: a 350 ms delay, then repeats at 90 ms, shortening to 45 ms.
- **Gesture binding:** editing gestures bind to `textDocumentProxy.documentIdentifier` on touch start and cancel on document changes, so a held key cannot mutate a newly focused field.
- **Scope:** the editing keys use only the host document proxy. They do not touch the recording path, and they are disabled during active recording or while the model picker is open.

### Physical-device findings

- **Scroll edge blur and clipped lines:** on a physical iPhone running iOS 26 or later, the live preview `UITextView` and the model picker `UIScrollView` showed a Liquid Glass blur band at the scrolled edge (`topEdgeEffect`, `bottomEdgeEffect`, `leftEdgeEffect`, `rightEdgeEffect`), and the scrolled preview cut its top line in half. Hiding all four edge effects, setting `contentInsetAdjustmentBehavior = .never`, and sizing the preview to a whole number of `font.lineHeight` lines (two or three `.subheadline` lines within 60 pt, capped at Extra Extra Large Dynamic Type, zero text-container inset and padding), with scroll offsets snapped to line boundaries, removes both the blur band and the half-clipped line.
- **Provider SVG arcs:** Apple's CoreSVG asset compilation (`actool`) misread SVGO-minified arc flags such as `0 01`. All four provider SVGs are therefore stored as absolute `M`/`L`/`C`/`Z` cubic paths, with no arc commands.

## Opt-in cursor context and vocabulary · 2026-12-13

- **Privacy boundary:** `Options.cursorContext` defaults to `false` (omitted when false for backwards-compatible `Codable` storage). Both capture layers (`MacTarget` on macOS, `KeyboardController` on iOS) skip reading surrounding text when the toggle is off or when the focused field is secure (`kAXSecureTextFieldSubrole` / `isSecureTextEntry`), and every wire/transport builder independently guards user context behind `options.cursorContext`.
- **Bounded capture:** `CursorContext` sanitizes control characters and caps surrounding windows at 400 characters before, 200 selected, and 150 after. `CursorContextWindow.ranges(selection:documentLength:)` computes exact UTF-16 `NSRange` slices for macOS `kAXStringForRangeParameterizedAttribute`, degrading gracefully to partial or empty context when Electron or browser editors refuse parameterized reads.
- **Provider wire mapping:** Cleanup receives XML-delimited `<cursor_context>` and `<dictation>` blocks with a guardrail instruction to return only the insertion text. OpenAI Live/Batch and Custom batch receive a short collapsed `prompt`. Deepgram (`nova-3` / `nova-3-general` only, avoiding `nova-2` incompatibility) and xAI Grok receive repeated `keyterm` parameters. Gemini Live/Batch receive `customVocabulary` / `custom_vocabulary`. Apple On-device merges extracted terms into `SFSpeechRecognitionRequest.contextualStrings` (main app) and `AnalysisContext.contextualStrings[.general]` for `DictationTranscriber` on iOS 26.
- **App-name bias:** The former automatic spelling hint could produce isolated app-name turns in meetings. Speech requests now use only explicit vocabulary and opted-in context. Cleanup skips the former exact default instruction while preserving custom edits.
- **UI discovery:** A single cross-platform opt-in toggle (**Include cursor context**) lives in Settings → Text on both macOS (pure AppKit with a `.transient` `NSPopover`) and iOS (SwiftUI sheet), paired with an `ⓘ` info button listing provider support and a subtle per-provider indicator in Voice Settings and first-run setup.

## Build identification

[Spotify's version guide](https://community.spotify.com/forum/en/kb/articles/912-check-your-spotify-app-version) places version information in About on Mac. A [reported desktop build](https://community.spotify.com/forum/en/discussion/6155248/unable-to-change-the-playback-speed-of-podcasts-on-desktop) uses four numeric components and a g-prefixed suffix. Yapperly uses its existing three-component marketing version and a six-character Git prefix.

The shared Xcode schemes resolve HEAD before the sandboxed resource step. The Mac release script supplies YAPPER_REVISION because git archive omits the repository metadata.

## Mac distribution

The public download follows the latest GitHub release with a Yapperly-macOS.zip asset. A commit to main alone does not publish a Mac binary. The release workflow checks the signed and notarized ZIP before publishing the version tag’s draft.

## Distribution labels

Debug versus Release and the signing certificate cannot distinguish local release builds from distribution. The app targets default to development. The TestFlight and notarized Mac archive scripts override YAPPER_BUILD_CHANNEL and verify the archived channel and revision. For local source snapshots without Git metadata, set YAPPER_REVISION to the base SHA with a trailing * for local edits.

## Mac meeting mode · 2026-12-15

- The compact meeting indicator removes both waveform views while leaving capture and the elapsed timer running. The expanded and compact layouts share the same Stop action and top-right window anchor.

- Meeting capture previously pinned both the microphone ID and its label at startup. A change in Sound settings now triggers an in-place stream update. If the update fails, the recorder retains the previous label and retries. Switching between physical devices with different audio formats still needs a hardware check.

- A USB microphone supplied packed signed 24-bit stereo at 48 kHz. The recorder encoded the sound, but the meter rejected its six-byte frames. A synthetic signal at 0.25 RMS reproduced a zero reading before the fix and 0.25 afterwards. A direct two-second test with the physical device returned 188 buffers with varying levels. The meter reads three significant bytes per sample, including 24-bit data padded to four bytes.

- Closing the recording stream briefly occupies the recorder. Decoding, diarization, transcription and summary work use saved files and can run while another meeting records. Separate queued progress and results keep old callbacks from replacing a new meeting’s controls.

- A single maximum hid quieter microphone activity under system sound. The two meters now read independent PCM levels from recorded buffers. Synthetic mono Int16 and both interleaved and planar stereo Float32 buffers produced the expected RMS. The meeting scale renders signals below the dictation meter’s 0.002 cutoff.
- A local synthetic test with two alternating system voices produced three segments in A/B/A order through the built Mac plug-in. This checks repeated voice grouping, not accuracy on live calls. The Core ML model cache occupied about 22 MB on this Mac. Numbered voices are scoped to one recording, with no identity matching across calls.

- Core Audio input activity is a heuristic. A browser voice field can look like a call and an app may release its microphone on mute. The grace period and override reduce the risk of ending a recording early.
- A Teams window title is best effort. No meeting roster or active speaker feed is available from the mixed audio track. Names from self-introductions apply to a single passage only. The speaker editor supports corrections and splits without fabricating more precise times.
- Synthetic Mac UI checks exercised the recording waveform, determinate progress display and saving an edited name in a multi-passage transcript.

## Mac meeting mode · 2026-12-13

- **One file per source:** a fragmented QuickTime file with two audio tracks could not be opened after an unclean exit when one track started late. Only `mdat` had reached the disk. With one fragmented file per source and a five-second fragment interval, a process that exited mid-recording left both files readable up to their last fragment, about 20 of 24 seconds in the test.
- **Shared timeline:** ScreenCaptureKit delivers system audio only once something plays, so the two files start at different times. Each writer stores the presentation time of its first sample beside the file. The later track is shifted by whole 100 ms frames before turns are detected.
- **Speaker leak:** in a synthetic test the microphone track carried the other side at 18 % level and 60 ms late. No turn was attributed to the user for the leaked speech. This is not yet verified in real rooms, with real meeting apps or with loud speakers close to the microphone.
- **Turns instead of diarization:** the microphone defaults to the Mac account’s full name. **Others** can include several speakers in one turn, so a self-introduction can support attribution in a summary but cannot label the entire track. Progress keys still use Me and Them.
- **Meeting titles:** an explicit first-line title keeps a normal summary heading or opening sentence from becoming a filename if the model ignores the requested format. No additional provider call is needed.
- **Meeting rate limits:** HTTP 429 alone does not distinguish short request bursts from exhausted quota. Shortening silence reduces audio volume, while batching consecutive turns reduces request count without combining speakers. Saved turns remain separate to keep older recordings resumable.
- **Call detection:** Core Audio process objects report which processes read from an input device. Calling apps often capture in helper processes, so known apps are matched by bundle ID prefix. Browsers and chat apps need a longer hold than calling apps because dictation fields and voice notes open the microphone briefly.
- **Still assumed:** ScreenCaptureKit capture, the permission prompts and provider transcription of short turns were not exercised by automated checks.

## Adaptive dictation waveform · 2026-12-19

On iPad (both in `.measurement` AVAudioSession capture and WebKit `getUserMedia` with echo cancellation off), speaking at desk distance often yields 0.0015–0.006 RMS. With a fixed 0.002 cutoff and 16-point keyboard height, normal speech rendered close to the 3-point baseline dot. `MicrophoneHistory` now tracks a decaying recent-peak envelope (`0.945` per frame) above a `0.0005` visual floor with a `0.004` minimum reference ceiling (while keeping `shouldDiscardShortcut` at the `0.002` speech threshold), and `KeyboardController` increases the keyboard meter to 24 points (adjusting `previewMaxHeight` from 60 to 52 within the 80-point stage). `LevelCoalescer` also retains the maximum RMS across coalesced frames so brief speech peaks are not overwritten before rendering. Only the display uses the adaptive curve; cloud upload trimming (`PauseFilter`) still uses `0.002` RMS.

## Keyboard translation · 2026-12-19

- **Decide at finish:** a persistent translate mode fails silently when it is left on. Offering the choice only while listening keeps the idle keyboard unchanged and puts the decision after the user has spoken. Both finishes stay one tap.
- **Separate from cleanup:** translation needs a text model but not the editable cleanup instructions, which ask for the original language. A fixed instruction translates and tidies in one request, so translation works with cleanup off.
- **Second Keychain item:** the speech profiles are stored as a bare array. Adding the text provider to that payload would make profiles published by an older app undecodable until the app runs again. A second item under the same service keeps old publications valid, and the existing service-wide delete revokes both.
- **Restoring the original:** [UITextDocumentProxy](https://developer.apple.com/documentation/uikit/uitextdocumentproxy) can insert, delete backward from the cursor and read a host-chosen window of surrounding text. It cannot replace a range. The keyboard therefore deletes the translated insertion only when the text before the cursor still ends with it, or with a window of at least 12 characters that lies wholly inside it. Edits through the key row end the offer. Anything else copies the other wording to the clipboard. Both wordings stay in memory, so swapping back to the translation reuses the same rule and sends nothing to the provider.
- **Still assumed:** how much text each host exposes before the cursor, and that one `deleteBackward` removes one Swift `Character` in every host. Neither is covered by automated checks. See the device checklist in `validation.md`.

## Keyboard idle layout and screen wake · 2026-12-19

- **Second finish button only while listening:** the translate button is added to the action row and its 38% width constraint activated only while listening, and both are removed afterwards. Leaving it hidden in the stack view with that constraint active squeezed the whole idle keyboard to about half width. The idle row is again a single full-width Dictate button.
- **Screen stays on while capturing:** the host app owns the idle timer, so a long take could dim or lock the screen and end the capture. `VoiceCapture` set `isIdleTimerDisabled` for the life of a take and also requested a web Screen Wake Lock in the capture page. Neither worked on a device. See the next section.

## Keyboard screen wake and interrupted takes · 2026-12-19

On an iPhone 18 Pro Max the screen still dimmed and locked during a long direct take, the keyboard went away and the take was discarded.

- **Why the first attempt did nothing:** it was one mechanism tried twice. In WebKit, a granted Screen Wake Lock on iOS ends in [the idle timer switch of the process's own `UIApplication`](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/PAL/pal/system/ios/SleepDisablerIOS.mm), the same switch the native call sets, and a playing `<video>` in the page ends there too. In a keyboard extension that object belongs to the extension, not to the host app whose idle timer is running. The lock was probably never granted either: [WebKit rejects the request](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/Modules/screen-wake-lock/WakeLock.cpp) without a recent user tap in the page, and the capture page is never touched. This is read from WebKit's source. The keyboard now logs what the lock answered and whether an application object exists, so a device log can confirm it.
- **A silent film instead:** `ScreenWake` plays 30 seconds of black video, 64 by 64 pixels with no audio track, in a muted looping `AVQueuePlayer` hidden behind the action button, and asks `ProcessInfo` for a display-sleep activity. Video playback asks the system to keep the display on without going through the idle timer switch. The film is embedded as text and written to the extension's temporary folder, because the player needs a file. On macOS, AVFoundation plays it. **Whether iOS keeps the display on for a player owned by a keyboard extension is not yet confirmed on a device.**
- **For the whole take:** the wake request used to end with the microphone at Finish. It now follows the take, from Starting through Translating, and ends on completion, failure, cancellation and dismissal.
- **Interrupted takes are kept:** a lock or dismissal used to reset the take. Now listening stops, the captured audio is transcribed and the result waits in memory. It is offered, never inserted unasked: **Insert** in the document it was spoken into, **Copy** anywhere else. A field change during a take is handled the same way instead of cancelling with a notice. iOS may build a new keyboard controller each time the keyboard appears, so the request and result live in one process-wide object rather than in the controller.
- **Suspension:** the extension asks for background time with `performExpiringActivity`, and iOS decides how much it gets. A cloud request cut off by suspension fails, so a Batch or on-device take keeps its audio in memory and runs again when the keyboard returns. A Live take stores no audio and falls back to the words already received.
- **Still assumed:** that the film keeps the display on, that it does not disturb WebKit's microphone capture, that iOS reports the same document identifier for the same field after an unlock (otherwise the offer is Copy rather than Insert), and how long a suspended extension process survives. None of this is covered by automated checks. See the device checklist in `validation.md`.

## Text model picker · 2026-12-19

The text model for cleanup and translation is chosen from the text provider's own model list, requested with the key in use, so a key restricted to a few models shows only those. The Google list is paged `models` with `generateContent`; OpenAI-compatible providers use `GET {base}/models`. The list never contains more than the provider returned. Models whose names mark speech, image, embedding, moderation or live audio are left out of the default view, and **Show all models** lists everything. If a provider returns nothing usable, or no key is available, the picker is replaced by a text field, and **Other…** always allows typing an ID. Listing models sends only the key, no transcript. A model that appears is not proven to work for chat, so **Test connection** still applies. The Mac preferences window still uses a text field.
