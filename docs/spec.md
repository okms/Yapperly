# Product scope

Yapperly is an independent MIT-licensed dictation client for macOS 15+ and iOS 18+. There is no Yapperly account, backend, telemetry, bundled speech model or paid tier. Source features may be newer than the binaries available from Releases; the README identifies that distinction.

1. Choose Gemini, OpenAI, xAI or Deepgram in Live or batch mode, or a custom OpenAI-compatible batch endpoint. Model browsing shows three views: Recommended has the offline built-in choice for that provider and mode; Compatible uses advertised API capabilities and speech-oriented model names as guidance; All models contains the IDs returned by the provider catalog. Discovery is explicit and sends no audio. Search and manual model entry are always available. Compatibility signals do not guarantee access or service behavior. Warn when advertised capabilities do not match the selected protocol. Keep the documented xAI speech fallback in Recommended when its general catalog omits it. Each accepts a model ID. Prevent known transport mismatches. Support custom IDs through explicit transport selection. Validation and dictation share request builders.
2. Keep credentials on the device in Keychain. Scope compatible keys to their configured HTTPS base. Never forward a redirected request. Test with synthetic silence or a short Live handshake.
3. Start, stop or cancel dictation. Show provisional words during streaming. Accept final text only for delivery. Keep batch PCM in memory and offer an explicit five-minute retry using the same route and settings after failure. User cancellation discards the take; an operating system background expiration may preserve the captured portion when possible. Handle denial, slow connections and malformed replies visibly.
4. Optionally polish the result with a separately chosen text provider and editable instructions. Retain original text on cleanup failure. Do not send clipboard or surrounding text.
5. Provide editable output, copy, and platform-specific delivery. Mac insertion verifies the target app and focused field; failed insertion offers review or clipboard delivery. iPhone keyboard delivery uses a current, single-use result and preview tied to its handoff ID.
6. Optional local history has user-controlled retention and playback. File import decodes supported audio/video locally. Optional Apple speech requires on-device support and never silently falls back to network recognition.
7. Mac meeting capture, encrypted nearby phone microphone transfer, reviewed writing-settings transfer, Live Activities and App Intents are separate explicit workflows. Nearby sessions require paired acceptance and bounded messages. A local CLI/MCP interface applies local writing rules only.
8. Do not silently retry with another provider or transmit surrounding text. Cloud audio and optional cleanup text go only to the selected endpoint.

Out of scope are conversational voice responses, a Yapperly sync server, automatic cloud fallback, a complete catalog of proprietary vendor protocols and bundled speech weights. Nearby transfer is device-to-device, opt-in and not account sync.

## First launch and consent

- A new install offers provider setup in the main app. It can be skipped, and the app remains usable for editing or copying text. Provider setup is available later from Settings.
- Explain where audio will be sent and that usage may cost money before the first recording. Ask for microphone access only when the user starts dictation. If access was denied, offer the app's system Settings page.
- Keep the iOS keyboard optional. Its guide has an **Open Yapperly Settings** action that asks iOS to open the app's Settings page. If Settings opens at the top level, choose Apps → Yapperly. From there, enable Yapperly under Keyboards and turn on Allow Full Access if using shared transcript insertion. Include the fallback path through General → Keyboard → Keyboards → Add New Keyboard if the extension is absent.
- Explain that Full Access is used for transcript sharing, and the keyboard does not receive the API key or record audio. The containing app records and contacts the selected provider. The keyboard cannot launch audio capture by itself.
- On macOS, explain that Accessibility enables cursor insertion. Keep clipboard delivery available when Accessibility is not granted, and link to the relevant system privacy settings.
- Show consent status again when returning from system Settings. A settings guide may explain permissions but must not request them merely because it was opened.

## Delivery policy

- Mac external dictation defaults to Right Command and a nonactivating status panel. An isolated tap toggles, a hold starts after 250 ms and release finishes only the session created by that hold. An interrupted modifier chord must not cause delivery. Key and mode are changeable in Settings. Control–Option–Space remains available. A changed destination keeps the result in the app. Direct insertion requires a matching accessible element. If insertion is unavailable and the app still matches, use the clipboard.
- iPhone keyboard recording is explicitly started in the main app and stops after 90 seconds at most. The keyboard can finish or cancel it. Delivery checks the request ID, age and size (64 KiB of UTF-8). The keyboard claims a pending result once before inserting it. Editing or restoring the host result invalidates its matching pending handoff and preview. Ordinary sessions stop after ten minutes.
- Keyboard layouts follow the current language by default and can be changed explicitly. Norwegian Bokmål and Nynorsk have distinct language identifiers. A single input can be undone only while the inserted text and saved context before and after the cursor still match.
- A connection test validates the service response without requiring speech from silence. Actual dictation needs nonempty output. Reusing an ended stream is prohibited.
