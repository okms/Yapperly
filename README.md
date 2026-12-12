<img src="App/Assets.xcassets/Songbird.imageset/Bird.png" width="80" alt="Yapperly songbird">

# Yapperly

**Only you yap, not the app.**

Yapperly turns speech into text on Mac and iPhone. Use a selected cloud provider with your own key, or Apple on-device speech where supported. There’s no Yapperly account or server. Cloud providers may charge for usage.

[Website](https://yapperly.okms.me/) · [Providers and models](docs/providers.md) · [Privacy](docs/validation.md) · [MIT license](LICENSE)

## Get Yapperly

**[Download for Mac](https://github.com/okms/Yapperly/releases/latest/download/Yapperly-macOS.zip)** · [Release notes and checksum](https://github.com/okms/Yapperly/releases/latest)

Unzip the download, drag Yapperly into Applications and open it. The signed, notarized app runs on Apple silicon and Intel Macs with macOS 15 or later.

The download is the published 0.3.0 (3) release. The repository source is ahead of that binary; features described below may require building the current source until a newer release is published. The iPhone beta will be distributed through TestFlight. There’s no public invite link yet.

## Dictate your first note

1. Choose your provider, enter your API key and select **Save and continue**. Norwegian and English are selected by default. Choose **Languages** for Auto, one language or a pair. Yapperly saves your key in Keychain.
2. Select **Start dictation** and allow microphone access. Wait for **Listening**, then speak.
3. Select **Finish**. Edit or copy the text before starting another recording, which replaces the result.

**Live** sends audio to your provider as you speak. **Batch** waits until you finish. Optional **Cleanup** sends the transcript to a text model using instructions you can edit. You can restore the original wording. Current source also supports Apple on-device speech, audio/video file import, short-lived failed batch retry, and optional local history. [See providers and data handling](docs/providers.md).

## Dictate in other apps

### Mac

Leave Yapperly running and place the cursor where you want to write. Tap **Right Command** to start, then tap again to finish. You can also hold it for at least a quarter second, wait for **Listening**, speak and release. Releasing while it connects cancels the recording.

Single modifier shortcuts and direct insertion require Accessibility permission. For clipboard delivery without that permission, choose **Control–Option–Space** under **Settings → Dictation shortcut**. You can also start from the menu bar. Current source includes meeting capture, configurable launch behavior, writing rules and a local MCP/CLI interface.

If insertion fails, Yapperly normally copies the transcript. Enable **Paste when cursor insertion fails** to request a paste in the original field and restore the clipboard if it is still unchanged. If you switch apps or fields, check Yapperly for the result.

### iPhone

The optional Yapperly keyboard has one large dictation button. Use the globe to return to Apple’s keyboard for typing. Secure fields and some apps block third-party keyboards.

1. In **Settings → Apps → Yapperly → Keyboards**, enable Yapperly and **Allow Full Access**. If missing, add it under **General → Keyboard → Keyboards → Add New Keyboard**.
2. On iOS 26 or later, open Yapperly, save your speech provider and key, and allow microphone access. Open the app once after upgrading to share an existing configuration. Cloud dictation requires no Apple speech download.
3. In a text field, hold the globe, choose Yapperly and tap **Dictate**. Wait for **Listening**, speak, then tap **Finish and insert**. Stay in that field until insertion finishes. Switching keyboards cancels the take. Live audio already sent cannot be recalled.

Direct keyboard dictation is experimental. The keyboard uses the selected speech provider for up to ten minutes. Live sends audio as you speak. Batch uploads when you finish. The keyboard displays the provider, mode and model. Live previews follow incoming words and corrections. Only the final text is inserted. Direct takes skip cleanup and history. For an offline alternative, select **On-device** and prepare Apple speech for the chosen language in the app.

**Switch models** by tapping the model name on the idle keyboard. Choose Live or Batch for your provider where available. To add another saved provider, open **Yapperly → Settings → Keyboard shortcuts**, enable the desired models and save. The app shares these speech profiles and keys through device-only Keychain. Switching changes only the keyboard. Updating the shared configuration restores the app’s selection.

For earlier iOS versions or a separate app-managed recording, start a keyboard recording in Yapperly or run **Toggle Yapperly Dictation** in Shortcuts. Select Yapperly with the globe, tap **Finish**, then **Insert**. This separate session lasts up to 90 seconds.

For a nearby microphone or writing settings transfer, open **Dictation tools → Nearby devices** on both devices and select **Find nearby Yapperly devices**. Connect to the name shown on the other device and accept the pairing there. The receiver can review or discard the transfer before saving settings or starting transcription. Disconnecting discards pending transfers.

The **Toggle Yapperly Dictation** shortcut starts recording and shows a Live Activity on iPhone. Run it again to finish and copy the result. These source features have not all been exercised on physical hardware.

## Build from source for development

You’ll need a Mac with Xcode. For cloud dictation, get a key from Google, OpenAI, xAI, Deepgram, or an OpenAI-compatible transcription service.

```sh
git clone https://github.com/okms/Yapperly.git
cd Yapperly
open Yapperly.xcodeproj
```

- **Mac** — Choose **YapperlyMac** and press ⌘R. Requires macOS 15 or later.
- **iPhone** — Choose **YapperlyPhone** and an iOS 18 or later simulator to try the interface. For a physical phone, [configure signing](#iphone-signing) first.

### iPhone signing

For an iPhone, select your Apple development team for YapperlyPhone, YapperlyKeyboard and YapperlyActivity. Use a unique reverse-DNS `YAPPER_PREFIX` at project level. Register the same App Group, `group.<prefix>.Yapperly`, on the phone and keyboard targets. Use Xcode to run on the device. A team with the App Groups capability is required for keyboard sharing. Keep personal signing changes local.

## Build and test

Run `Scripts/verify.sh` for the full offline build and test pass. The generated project is committed. XcodeGen 2.49.1 is needed only to regenerate it from `project.yml`. The app has no third-party runtime packages.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
xcodebuild -project Yapperly.xcodeproj -scheme YapperlyMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath .build/Mac CODE_SIGN_IDENTITY=- build
xcodebuild -project Yapperly.xcodeproj -scheme YapperlyPhone -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/Phone build
```

Tested with Xcode 27.2. Run `Scripts/test-onboarding.sh` to test setup and microphone permissions in a disposable simulator.

## Contributing

Read the [contributor guide](AGENTS.md), [app specification](docs/spec.md) and [protocol notes](docs/findings.md). Yapperly is [MIT licensed](LICENSE). Provider services have their own terms.
