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

Open **Browse models** in Settings (on iPhone and iPad under **Models → Speech model**) or expand the model during setup.

- **Recommended** shows the built-in model for the selected provider and mode, even offline.
- **Compatible** lists models with matching advertised capabilities and likely speech models when a provider’s metadata is limited. This is guidance, not a guarantee of access or a successful request.
- **All models** shows every ID returned by that provider’s catalog, including models intended for other tasks.

Choose **Discover models** to refresh the catalog. Discovery sends a catalog request but no audio. Search the results, or type any model ID yourself. For Grok, the documented transcription model remains in Recommended if its general catalog does not list it. Each mode remembers its own model, while Live and batch share that provider’s key. A warning explains when a model’s advertised capabilities may not match the chosen protocol.

## Language and custom models

Choose Live or batch explicitly for custom IDs. Google IDs accept one optional `models/` prefix. The text-only Live route does not support the conversational `gemini-4-live` model. Choose Auto, one language or two from the list. The default pair is Norwegian Bokmål and English. Gemini Transcribe, GPT Transcribe and Nova-3 accept multiple language hints. Other routes may use provider defaults for a pair. Auto leaves recognition to the provider. Language coverage and switching quality depend on the model.

Apple on-device speech requires Speech Recognition permission and a recognizer that supports on-device processing for the selected locale. Availability depends on the OS and installed language support. The app explicitly requires on-device recognition; it does not silently fall back to network speech. Audio/video import decodes audio locally before the selected transcription route processes it. Cloud routes still upload the decoded audio to that provider.

## Optional cleanup and cursor context

Cleanup sends your transcript to a text model. Choose a Google or compatible chat model and edit the instructions. You can restore the unedited transcript afterward. The same compatible base is used for compatible speech and text. Use only trusted HTTPS endpoints that accept Bearer authentication.

**Offer translation on the keyboard** (Settings → Translation, iOS 26 or later) is off by default and independent of cleanup. It uses the same text provider and model. When on, that provider’s key is shared with the keyboard through device-only Keychain, and the transcript is sent to it only for takes you finish with the translation button. Translation uses a fixed instruction and never includes cursor context. Optional writing rules you type in Settings → Writing rules are appended to both cleanup and translation requests. They are empty by default.

**Include cursor context** (Settings → Cursor context on iPhone and iPad, Settings → Text on Mac) is **off by default**. When enabled, Yapperly reads a bounded window around the active cursor (up to 400 characters before, 200 selected, and 150 after; always skipping password/secure fields and never saving context to history or logs) and includes it where supported:

| Target | How opt-in cursor context is used |
| --- | --- |
| Cleanup (Google Gemini & OpenAI-compatible) | In Mac cursor dictation, receives the full bounded before/selected/after window (works with any speech provider). On iPhone and iPad the text model never receives cursor context |
| OpenAI Live & Batch | Sends a short preceding snippet in `prompt` |
| Google Gemini Live & Batch | Sends salient terms around the cursor in `customVocabulary` / `custom_vocabulary` |
| Deepgram Live & Batch (`nova-3` / `nova-3-general`) | Sends salient terms around the cursor as `keyterm` query parameters |
| xAI Grok Live & Batch | Sends salient terms around the cursor as `keyterm` parameters |
| Custom (OpenAI-compatible batch) | Sends a short preceding snippet in the multipart `prompt` field |
| Apple On-device | Uses extracted terms locally as contextual hints (`contextualStrings` / `AnalysisContext`); nothing is uploaded |

Speech and cleanup requests omit the built-in app-name hint. First-run setup and Mac Settings display a per-provider cursor-context indicator. On iPhone and iPad, Settings shows how the selected speech provider uses the context under the toggle once it is on. On iPhone and iPad the **How providers use it** row under the toggle lists provider support; on Mac an info button (`ⓘ`) beside the toggle does.

## Test your connection

The connection test opens a Live session or sends one second of silence. With cleanup or keyboard translation enabled, it also submits a sample sentence for each, together with any writing rules. The cleanup check sends the instructions entered in Settings even while a writing preset replaces them or skips cleanup. Provider charges may apply.

## Additional source workflows

The current source also has optional history with retention controls, explicit same-route retry of a failed batch take for up to five minutes, and Mac meeting capture. Retry uses the original settings and remains in memory; it does not switch providers automatically. Nearby phone microphone capture and writing settings transfer require explicit encrypted peer pairing and user acceptance on the receiving device. These features do not establish that the latest published binary contains them; see the version note in the README and verification record in `validation.md`.
