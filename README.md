<img src="App/Assets.xcassets/Songbird.imageset/Bird.png" width="80" alt="Yapperly songbird">

# Yapperly

**Only you yap, not the app.**

Yapperly turns speech into text on Mac and iPhone. Use a selected cloud provider with your own key, or Apple on-device speech where supported. There’s no Yapperly account or server. Cloud providers may charge for usage.

[Website](https://yapperly.okms.me/) · [Providers and models](docs/providers.md) · [Privacy](docs/validation.md) · [MIT license](LICENSE)

## Get Yapperly

**[Download for Mac](https://github.com/okms/Yapperly/releases/latest/download/Yapperly-macOS.zip)** · [Release notes and checksum](https://github.com/okms/Yapperly/releases/latest)

Unzip the download, drag Yapperly into Applications and open it. The signed, notarized app runs on Apple silicon Macs with macOS 15 or later.

[Mac 0.5.0](https://github.com/okms/Yapperly/releases/tag/v0.5.0) adds voice isolation, instructions for a specific speech or cleanup model, placeholders in cleanup instructions, and a switch for sending your dictionary to speech and text providers. Choose **Check for Updates…** in the menu bar to check manually. See [TestFlight builds and distribution](docs/distribution.md#iphone-and-ipad) for the iPhone beta. [Check availability and join the iOS beta on TestFlight](https://testflight.apple.com/join/sSNv619J).

## Dictate your first note

1. Choose your provider, enter your API key and select **Save and continue**. Norwegian and English are selected by default. Choose **Languages** for Auto, one language or a pair. Yapperly saves your key in Keychain.
2. Select **Start dictation** and allow microphone access. Wait for **Listening**, then speak.
3. Select **Finish**. Edit or copy the text before starting another recording, which replaces the result.

**Live** sends audio to your provider as you speak. **Batch** waits until you finish. Optional **Cleanup** sends the transcript to a text model using instructions you can edit. You can restore the original wording. Optional **Include cursor context** (off by default; under Settings → Text on Mac and Settings → Cursor context on iPhone and iPad, each with a list of provider support) lets Mac cursor dictation and iOS keyboard dictation share a small bounded window around your cursor with supported speech and cleanup providers, while always skipping password fields. Current source also supports Apple on-device speech, audio/video file import, short-lived failed batch retry, and optional local history. [See providers and data handling](docs/providers.md).

**Voice isolation** is on by default, on Mac under **Settings → Voice** and on iPhone and iPad under **Settings → Dictation**. Yapperly then keeps your voice and removes background sound on the device, before anything is sent. The app and Mac dictation use Apple’s sound isolation. The Yapperly keyboard uses Apple’s voice processing, which reduces steady noise and echo. This is Yapperly’s own setting: it does not change the Mic Mode in Control Center, which only you can choose. Turn it off to record the unprocessed microphone, for example if soft words go missing. It changes how audio is captured, not where it is sent. Mac meeting recordings are not affected.

## Dictate in other apps

### Mac

Leave Yapperly running and place the cursor where you want to write. Tap **Right Command** to start, then tap again to finish. You can also hold it for at least a quarter second, wait for **Listening**, speak and release. Releasing while it connects cancels the recording.

While dictating with Right Command, press **Shift + Right Command** to insert the result and send it with Enter. This works only after Yapperly confirms a direct insertion or paste.

Allow Yapperly in **System Settings → Privacy & Security → Accessibility** for single modifier shortcuts and cursor insertion. For clipboard delivery without that permission, choose **Control–Option–Space** under **Settings → Dictation shortcut** or use **Dictate at cursor** in the menu bar.

**Switch models** from Yapperly’s menu bar icon between recordings. The icon is a monochrome singing songbird and shows a recording dot while busy. Under **Speech model**, choose a saved provider’s Live or Batch model, or On-device. The checkmark shows your current choice. Use **Settings** to save another key or change the model ID for a mode. The choice applies to the Mac app and its shortcut. Language and cleanup settings stay in effect.

Choose the floating panel's style under **Settings → Dictation shortcut → Dictation panel**: **Bottom panel** (default), **Bottom capsule**, **Notch** or **Top center**. **Bottom panel** and **Top center** show the provider, mode and model on native translucent glass that follows Light and Dark appearance. **Bottom capsule** is a compact glass pill with an inline waveform. **Notch** integrates with the dark camera housing on notched displays and falls back to top-center glass on external or narrow displays. Bottom styles grow upward; **Top center** and **Notch** grow downward. In Live mode the panel grows to show the latest lines as the provider sends updates. Only the final text goes into the document. Batch waits until you finish.

Stay at the original cursor until insertion finishes. If you switch apps, change fields or move the selection, Yapperly copies the text instead. **Copied to clipboard** means you can press **⌘V** to paste. You can also copy the result from the main window.

**Allow automatic paste** is on by default. Yapperly uses ⌘V first in Electron editors such as T3 Code and when other editors reject direct insertion. It only pastes in the original unprotected text field. After a confirmed paste it restores readable clipboard contents if you haven’t copied anything else. If Yapperly can’t verify an edit, check the field before pasting again.

### Record a meeting on Mac

Choose **Record meeting** from Yapperly’s menu bar icon. Yapperly records your microphone and your Mac’s sound, so it works with Teams, Zoom, FaceTime or a call in the browser. macOS asks for **Screen & System Audio Recording** the first time. No video is recorded. Get everyone’s permission before you record.

The indicator shows elapsed time and separate waveforms for the **Mic** and **Mac** tracks. Press **Stop** to transcribe. Yapperly labels the microphone with your Mac account name and distinguishes remote voices as **Speaker 1**, **Speaker 2** and so on. Choose **Speakers** to correct individual passages or **Rename throughout** to name a numbered voice across the transcript. Open or copy it from the indicator, or choose **Meeting transcripts** in the menu bar to see all of them.

For back-to-back meetings, choose **Record new meeting** on the progress panel or in the menu bar. Transcription continues in the background. When the new recording stops, its transcript joins the queue.

The audio stays on your Mac until the transcript is saved, and is then deleted. If the Mac restarts, the app quits or the provider fails midway, Yapperly keeps the audio and offers to transcribe it again.

Under **Settings → Meetings**, **Distinguish remote speakers on this Mac** is on by default. It downloads a model once, then analyzes the Mac audio locally. Speaker changes may increase the number of requests to your selected transcription provider. Very brief or overlapping speech can be misattributed. Without usable speaker information, remote voices appear as **Others**.

You can also have Yapperly ask or automatically record detected calls and add a title and summary written by your text model. Summaries send the transcript, including your account name, to the text model. Call detection and summaries are off by default.

### iPhone

The optional Yapperly keyboard on iPhone and iPad has one dictation button above quick editing keys: comma, period, space bar (hold and drag to move the cursor), repeat backspace and Enter/Return. Cloud routes show the provider and Live or Batch icons beside the model name; On-device shows its on-device icon and label. Use the globe to return to Apple’s keyboard for typing. Secure fields and some apps block third-party keyboards.

1. In **Settings → Apps → Yapperly → Keyboards**, enable Yapperly and **Allow Full Access**. If missing, add it under **General → Keyboard → Keyboards → Add New Keyboard**.
2. On iOS 26 or later, open Yapperly, save your speech provider and key, and allow microphone access. Open the app once after upgrading to share an existing configuration. Cloud dictation requires no Apple speech download.
3. In a text field, hold the globe, choose Yapperly and tap **Dictate**. Wait for **Listening**, speak, then tap **Finish and insert**. Stay in that field until insertion finishes. Switching keyboards cancels the take. Live audio already sent cannot be recalled.

Direct keyboard dictation is experimental. The keyboard uses the selected speech provider for up to ten minutes. Live sends audio as you speak. Batch uploads when you finish. The keyboard displays the provider, mode and model. Live previews follow incoming words and corrections. Only the final text is inserted. Direct takes skip cleanup and history.

**Translate a take** by turning on **Settings → Translation → Offer translation on the keyboard** and choosing a language. It works with or without cleanup and uses the same text provider, whose key is then shared with the keyboard through device-only Keychain. While you dictate, a second button beside **Finish** ends the take and inserts it in that language, so you can speak Norwegian and insert English. Tap **Original** afterward to put back what you said, and the language name to return to the translation. You can switch back and forth until you type or start a new take. If translation fails, the spoken text is inserted instead.

**Add your own writing rules** under **Settings → Writing rules** when cleanup or translation is on, for example “Never use em dashes.” The field is empty by default and applies to both.

For an offline alternative, select **On-device** and save. Yapperly automatically prepares Apple speech for the keyboard’s language.

**Switch models** by tapping the model name on the idle keyboard. Choose Live or Batch for your provider where available. To add another saved provider, open **Yapperly → Settings → Keyboard → Models on the keyboard**, enable the desired models and save. The app shares these speech profiles and keys through device-only Keychain. Switching changes only the keyboard. Updating the shared configuration restores the app’s selection.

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

Run `Scripts/verify.sh` for the full build and test pass. The generated project is committed. XcodeGen 2.49.1 is needed only to regenerate it from `project.yml`. The Mac extras bundle uses [FluidAudio](https://github.com/FluidInference/FluidAudio) for local speaker diarization. It and the iPhone and iPad app also use it to run downloaded speech models. Xcode fetches the pinned package on first build. See [credits](Mac/Resources/DiarizationNotices.txt).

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

Read the [contributor guide](AGENTS.md), [app specification](docs/spec.md) and [protocol notes](docs/findings.md). Changes land through pull requests. Yapperly is [MIT licensed](LICENSE). Provider services have their own terms.
