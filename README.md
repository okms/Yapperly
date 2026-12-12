<img src="App/Assets.xcassets/Songbird.imageset/Bird.png" width="80" alt="Yapperly songbird">

# Yapperly

**Only you yap, not the app.**

Yapperly turns speech into text on Mac and iPhone. Bring your own API key, speak, and paste the result wherever you write. There’s no Yapperly account or server. Your provider may charge for usage.

[Website](https://yapperly.okms.me/) · [Providers and models](docs/providers.md) · [Privacy](docs/validation.md) · [MIT license](LICENSE)

## Get Yapperly

**[Download for Mac](https://github.com/okms/Yapperly/releases/latest/download/Yapperly-macOS.zip)** · [Release notes and checksum](https://github.com/okms/Yapperly/releases/latest)

Unzip the download, drag Yapperly into Applications and open it. The signed, notarized app runs on Apple silicon and Intel Macs with macOS 15 or later.

The iPhone beta will be distributed through TestFlight. There’s no public invite link yet.

## Dictate your first note

1. Choose your provider, enter your API key and select **Save and continue**. The recommended model is a good starting point. Yapperly saves your key in Keychain.
2. Select **Start dictation** and allow microphone access. Wait for **Listening**, then speak.
3. Select **Finish**. Edit or copy the text before starting another recording, which replaces the result.

**Live** sends audio to your provider as you speak. **Batch** waits until you finish. Optional **Cleanup** sends the transcript to a text model using instructions you can edit. You can restore the original wording. [See the model and language options](docs/providers.md).

## Dictate in other apps

### Mac

Leave Yapperly running and place the cursor where you want to write. Tap **Right Command** to start, then tap again to finish. You can also hold it for at least a quarter second, wait for **Listening**, speak and release. Releasing while it connects cancels the recording.

Single modifier shortcuts and direct insertion require Accessibility permission. For clipboard delivery without that permission, choose **Control–Option–Space** under **Settings → Dictation shortcut**. You can also start from the menu bar.

If insertion fails, Yapperly may replace the clipboard with your text. If you switch apps or fields, check Yapperly for the result.

### iPhone

You can always copy text from the app. To insert it with the optional keyboard instead, follow these steps.

1. Open **Settings → Apps → Yapperly → Keyboards**. Enable Yapperly and **Allow Full Access** so the app can share the transcript with the keyboard. If it’s missing, add it under **General → Keyboard → Keyboards → Add New Keyboard**.
2. Tap **Start keyboard recording** in Yapperly. Wait for **Listening** before switching apps. The keyboard can’t start the microphone itself.
3. Use the globe key to choose Yapperly, then finish and insert. Secure fields and some apps block third-party keyboards.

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

For an iPhone, select your Apple development team for **both** YapperlyPhone and YapperlyKeyboard. Use a unique reverse-DNS `YAPPER_PREFIX` at project level. Register the same App Group, `group.<prefix>.Yapperly`, on both targets. Use Xcode to run on the device. A team with the App Groups capability is required for keyboard sharing. Keep personal signing changes local.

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
