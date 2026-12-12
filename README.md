<img src="App/Assets.xcassets/Songbird.imageset/Bird.png" width="84" alt="Yapperly songbird">

# Yapperly

Dictate with your own provider key on Mac or iPhone. Yapperly sends speech straight to the provider you select. There is no Yapperly server or account.

## Start here

1. Open `Yapperly.xcodeproj` with Xcode 27.2 or a compatible Swift 6 toolchain. Run **YapperlyMac** on macOS 15+ or **YapperlyPhone** on iOS 18+. Device signing is described below.
2. On first launch, select a provider and enter its key. Google starts with `gemini-transcribe-live-1`. Your key is saved in Keychain. Choose **Later** to explore the app and configure a provider from Settings at any time.
3. Choose **Save and continue**, then **Start dictation**. Yapperly asks for microphone access when you start, with the reason shown beside the control. The first recording begins after consent.
4. Wait for **Listening**, speak, then choose **Finish**. You can edit, copy or clear the result. Starting a new recording replaces it. A provider connection test is available in provider settings. It opens a Live session or sends one second of silence. With cleanup enabled, it also submits a sample sentence. Provider usage can cost money.

| Route | Example | When audio leaves the device |
| --- | --- | --- |
| Gemini Live | `gemini-transcribe-live-1`, `gemini-3.5-transcribe-live` | As you speak |
| Gemini batch | `gemini-transcribe-1` | On finish |
| OpenAI Live | `gpt-live-transcribe` | As you speak |
| OpenAI batch | `gpt-transcribe` | On finish |
| Grok Live and batch | `grok-voice-transcribe-2.0` | As you speak or on finish |
| Deepgram Live and batch | `nova-3` | As you speak or on finish |
| Custom · batch (OpenAI compatible) | `whisper-1` at `https://api.openai.com/v1` | On finish |

Use **Browse models** in Settings or expand the model on the setup screen. **Recommended** shows the built-in model for the selected provider and mode, even offline. **Compatible** lists models with matching advertised capabilities and likely speech models when a provider’s metadata is limited. This is guidance, not a guarantee of access or a successful request. **All models** shows every ID returned by that provider’s catalog, including models intended for other tasks. Choose **Discover models** to refresh the catalog. Discovery sends a catalog request but no audio. Search the results, or type any model ID yourself. For Grok, the documented transcription model remains in Recommended if its general catalog does not list it. Each mode remembers its own model, while Live and batch share that provider’s key. A warning explains when a model’s advertised capabilities may not match the chosen protocol.

Choose the transport explicitly for custom IDs. Google IDs accept one optional `models/` prefix. The text-only Live route does not support the conversational `gemini-4-live` model. A blank language uses provider defaults. Deepgram Live defaults to English. The language field accepts tags such as `nb-NO`. Compatible servers receive the primary subtag.

**Cleanup** is optional. Choose a Google or compatible chat model and edit the instructions. You can restore the unedited transcript afterward. The same compatible base is used for compatible speech and text. Use only trusted HTTPS endpoints that accept Bearer authentication.

## Dictate across apps

**Mac.** Leave Yapperly running. In Settings → Dictation shortcut, choose a key and activation mode, then save. The default is Right Command. Tap it once to start and again to finish, or hold for at least a quarter of a second, wait for Listening, speak and release. Releasing while connecting cancels the hold. Choose Toggle or Push to talk to restrict the gesture. Single modifier shortcuts in other apps and direct insertion require Accessibility. For clipboard delivery without Accessibility, select Control–Option–Space. Disable conflicting shortcuts in other dictation apps. If insertion is unavailable, the result replaces the clipboard. If focus moved to another app or a detected field changed, review the text in Yapperly. The menu bar provides a second way to start, cancel and reopen the window.

**iPhone.** You can always copy from the main app. In the keyboard guide, tap **Open Yapperly Settings**. If Settings opens at the top level, choose **Apps → Yapperly**. Open **Keyboards**, enable Yapperly, then turn on **Allow Full Access** to let the keyboard and app share a transcript for insertion. If Yapperly is not listed, use Settings → General → Keyboard → Keyboards → Add New Keyboard. Full Access is required for keyboard insertion. You can skip it and use Copy in the main app. Choose **Start keyboard recording** in the main app, wait for **Listening**, switch to the destination, select Yapperly with the globe key, then finish and insert. The extension cannot start microphone capture on its own. Secure fields and some apps disallow third-party keyboards.

## Build

Run `Scripts/verify.sh` for the full offline build and test pass. The generated project is committed. XcodeGen 2.49.1 is needed only to regenerate it from `project.yml`. The app has no third-party runtime packages.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
xcodebuild -project Yapperly.xcodeproj -scheme YapperlyMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath .build/Mac CODE_SIGN_IDENTITY=- build
xcodebuild -project Yapperly.xcodeproj -scheme YapperlyPhone -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/Phone build
```

For an iPhone, select your Apple development team for **both** YapperlyPhone and YapperlyKeyboard. Use a unique reverse-DNS `YAPPER_PREFIX` at project level. Register the same App Group, `group.<prefix>.Yapperly`, on both targets. Use Xcode to run on the device. A team with the App Groups capability is required for keyboard sharing. Keep personal signing changes local.

See [specification](docs/spec.md), [protocol findings](docs/findings.md), [privacy and validation](docs/validation.md), and [contribution guidance](AGENTS.md). The [MIT license](LICENSE) covers this repository. Provider services have their own terms.
