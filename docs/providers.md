# Providers and models

| Route | Example | When audio leaves the device |
| --- | --- | --- |
| Gemini Live | `gemini-transcribe-live-1`, `gemini-3.5-transcribe-live` | As you speak |
| Gemini batch | `gemini-transcribe-1` | On finish |
| OpenAI Live | `gpt-live-transcribe` | As you speak |
| OpenAI batch | `gpt-transcribe` | On finish |
| Grok Live and batch | `grok-voice-transcribe-2.0` | As you speak or on finish |
| Deepgram Live and batch | `nova-3` | As you speak or on finish |
| Custom · batch (OpenAI compatible) | `whisper-1` at `https://api.openai.com/v1` | On finish |
| Apple on-device | Selected system speech locale | Stays on device when Apple reports on-device support |

## Choose a model

Open **Browse models** in Settings or expand the model during setup.

- **Recommended** shows the built-in model for the selected provider and mode, even offline.
- **Compatible** lists models with matching advertised capabilities and likely speech models when a provider’s metadata is limited. This is guidance, not a guarantee of access or a successful request.
- **All models** shows every ID returned by that provider’s catalog, including models intended for other tasks.

Choose **Discover models** to refresh the catalog. Discovery sends a catalog request but no audio. Search the results, or type any model ID yourself. For Grok, the documented transcription model remains in Recommended if its general catalog does not list it. Each mode remembers its own model, while Live and batch share that provider’s key. A warning explains when a model’s advertised capabilities may not match the chosen protocol.

## Language and custom models

Choose Live or batch explicitly for custom IDs. Google IDs accept one optional `models/` prefix. The text-only Live route does not support the conversational `gemini-4-live` model. Choose Auto, one language or two from the list. The default pair is Norwegian Bokmål and English. Gemini Transcribe, GPT Transcribe and Nova-3 accept multiple language hints. Other routes may use provider defaults for a pair. Auto leaves recognition to the provider. Language coverage and switching quality depend on the model.

Apple on-device speech requires Speech Recognition permission and a recognizer that supports on-device processing for the selected locale. Availability depends on the OS and installed language support. The app explicitly requires on-device recognition; it does not silently fall back to network speech. Audio/video import decodes audio locally before the selected transcription route processes it. Cloud routes still upload the decoded audio to that provider.

## Optional cleanup

Cleanup sends your transcript to a text model. Choose a Google or compatible chat model and edit the instructions. You can restore the unedited transcript afterward. The same compatible base is used for compatible speech and text. Use only trusted HTTPS endpoints that accept Bearer authentication.

## Test your connection

The connection test opens a Live session or sends one second of silence. With cleanup enabled, it also submits a sample sentence. Provider charges may apply.

## Additional source workflows

The current source also has optional history with retention controls, explicit same-route retry of a failed batch take for up to five minutes, and Mac meeting capture. Retry uses the original settings and remains in memory; it does not switch providers automatically. Nearby phone microphone capture and writing settings transfer require explicit encrypted peer pairing and user acceptance on the receiving device. These features do not establish that the latest published binary contains them; see the version note in the README and verification record in `validation.md`.
