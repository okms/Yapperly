# First release

Yapperly is a personal dictation client for macOS 15+ and iOS 18+. No vendor account, backend, telemetry, bundled speech weights or paid tier.

1. Choose Gemini streaming, Gemini recorded audio or OpenAI-compatible recorded audio. Each accepts a model ID. Prevent known transport mismatches. Support custom IDs through explicit transport selection. Validation and dictation share request builders.
2. Keep credentials on the device in Keychain. Scope compatible keys to their configured HTTPS base. Never forward a redirected request. Test with synthetic silence or a short Live handshake.
3. Start, stop or cancel dictation. Show provisional words during streaming. Accept final text only for delivery. Keep batch PCM in memory. Handle denial, slow connections and malformed replies visibly.
4. Optionally polish the result with a separately chosen text provider and editable instructions. Retain original text on cleanup failure. Do not send clipboard or surrounding text.
5. Provide editable output, copy, and platform-specific delivery. Support Mac dictation without switching away from the target app and iPhone use across apps.
6. Keep transcripts transient unless the user explicitly exports them. Do not silently retry with another provider.

Out of scope for this iteration are conversational voice responses, server sync, remote microphones, agents, local inference and a complete catalog of proprietary vendor protocols.

## Delivery policy

- Mac external dictation uses Control–Option–Space and a nonactivating status panel. A changed destination keeps the result in the app. Direct insertion requires a matching accessible element. If insertion is unavailable and the app still matches, use the clipboard.
- iPhone keyboard recording is explicitly started in the main app and stops after 90 seconds at most. The keyboard can finish or cancel it. Delivery checks the request ID, age and size (64 KiB of UTF-8). The keyboard claims a pending result once before inserting it. Ordinary sessions stop after ten minutes.
- A connection test validates the service response without requiring speech from silence. Actual dictation needs nonempty output. Reusing an ended stream is prohibited.
