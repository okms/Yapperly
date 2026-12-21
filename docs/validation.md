# Data handling and verification

## Boundaries

- On Mac, update checks contact the public GitHub Releases API at launch, hourly and on manual request. GitHub receives standard network metadata such as your IP address. Version comparison runs locally. Checks send no recordings, transcripts, API keys or Git revision.

- Speech, text, optional instructions, language hints, and (only when explicitly enabled via **Include cursor context**) a bounded window around the active cursor go only to the selected endpoints. Live audio starts after setup acknowledgment. Cancel stops additional work, but it cannot retract already transmitted data. Google batch requests set `store` to false. Provider retention policies still apply. Secure/password fields are always excluded from cursor context, and surrounding text is never saved to history, logs, or keyboard status codes. Speech and cleanup requests omit the built-in app-name hint.
- API keys use the system Keychain. A compatible endpoint has its own account, keyed by the base URL. No automatic credential migration between URLs. To remove a previous key, enter that base again and choose Forget. Forget acts immediately. Provider models, language, base and instructions use ordinary app preferences. Keep sensitive material out of those fields.
- The main app holds active recordings in memory. Optional local history stores audio and transcripts according to the chosen retention setting. Failed batch audio stays in memory for five minutes for explicit same-route retry. Direct keyboard dictation keeps PCM in memory and uses on-device recognition. The app-started iOS keyboard path uses a protected App Group file for control messages and the latest requested output. A result expires after two minutes. Suspended apps cannot guarantee deletion at that instant. Copying or pasting also places data under the control of the OS or destination app.
- Local Apple Speech requires an available on-device recognizer and does not fall back to network recognition. File import decodes locally; cloud transcription sends the decoded audio to the selected provider. Nearby device transfer is optional, explicitly paired, encrypted by the platform session and requires receiving-side acceptance.
- The Mac shortcut checks the foreground process, focused element, selection and character count where accessible. It can read back the inserted range locally to verify delivery. Clipboard fallback replaces the current clipboard, including for a missing or protected field. A confirmed paste restores readable clipboard formats if the clipboard is unchanged. A newer copy takes precedence. Check Accessibility permissions again after changing a local signature.

## Checks on 12 December 2026

- Swift Testing runs offline with simulated provider replies, in-memory PCM and a mock socket.
- A separate one-time check used locally synthesized speech and a user-authorized Gemini key delivered through a pipe. The Swift client returned “The bluebird sings at 7 in the morning.” from both dedicated Live 1 and batch 1. Google cleanup returned “Please send the notes on Monday.” after a spoken Friday-to-Monday correction. This checked the provider client, not a physical microphone, Keychain enrollment or an installed device.
- The macOS app launched and showed the expected model. Entering a batch ID under Live blocked saving and directed the user to the correct route. The iPhone app launched in an iOS 26.5 simulator. An unsigned device build checks compilation and embedding only.
- Compatible provider tests use fixtures. No live compatible service has been charged or verified.

## Before distributing

1. With a disposable key, verify save, relaunch, forget and endpoint changes. Check denied microphone and lost-network states.
2. On Mac, hold the shortcut, wait for Listening and release. Check one insertion in a native editor and a browser text box. Repeat after moving the caret, switching fields or denying Accessibility. Confirm that no other field receives text and that the clipboard message matches the actual result. Check a long Live preview, a compact Batch take, a model change from the idle menu, cancellation and Bluetooth device changes.
3. On a signed iPhone, exercise background recording, keyboard insertion, cancellation, expiry, interruptions and Full Access denial. Check insertion cannot repeat. Test protected fields.
4. Test short and multi-turn speech, silence, word corrections, slow connections, text-provider failure and speech in the intended languages. Live completion uses a quiet interval after stream end because separate turn-completion events are not guaranteed. Check the final words before sending.
5. Sign and notarize a Mac distribution build or provision iOS for the intended audience. The local builds are for development.

## Direct keyboard checks on a physical iPhone

On iOS 26 or later, enable Full Access and save an on-device model with a supported language without visiting Keyboard settings. Verify automatic preparation, then change languages and verify the new language downloads. In an empty Notes field, select Yapperly and check that the microphone stays off until Dictate. Confirm the indicator appears, a short phrase inserts once after Finish, and Cancel stops capture without insertion. Repeat offline and past 90 seconds. Check denied access, absent language assets, interruptions and switching documents before recognition returns. Separately check app-started Finish and Insert. A simulator build does not verify microphone behavior in a third-party keyboard.

Keyboard translation has core tests for settings, request shape, the take phases and the restore rule. On a physical iPhone, still check: the second button appears only while listening and only after **Offer translation on the keyboard** is saved with a text key; a Norwegian take inserts once in English for both Live and Batch; Cancel during **Translating…** inserts nothing; a failed translation (offline, wrong text model) inserts the spoken text with a notice; **Original** restores a multi-sentence take in Notes, Messages and a web text field, the language chip brings the translation back, and several swaps in a row leave no stray or missing characters; and after moving the cursor a swap copies the other wording instead of editing the field.

On a physical iPhone with a short Auto-Lock time (30 seconds), also check that the idle keyboard shows Dictate at full width with translation on, and that the screen does not dim during a take longer than Auto-Lock and dims again after it ends. The keyboard logs `wake on`, `wake film` and `wake off` under the subsystem `org.yapperly.keyboard`. In `wake film`, `control 2` means the film is playing and `revived` counts how often a paused film was started again. In the same device log, SpringBoard reports the idle timer as `mode: Disabled` while the film holds it.

Interrupted takes have core tests for the offer rules only. On a physical iPhone, still check: locking the phone with the side button while listening, then unlocking, shows **Transcribing…** and then the spoken sentence with **Insert**, and one tap inserts it once; the same after switching to another keyboard and back, and after dismissing the keyboard and tapping the field again; tapping a different field or app during a take offers **Copy** there and never inserts, and going back to the first field offers **Insert**; the dismiss button discards the result; a Batch take locked without network runs again and completes after unlocking with network; a Live take locked mid-sentence offers the words already shown; and locking during **Translating…** offers the translation, or the spoken text if it failed. Note for each host app whether returning to the same field gives **Insert** or **Copy**, since that depends on whether iOS keeps the document identifier.

## Voice isolation checks on physical devices

Core tests cover the option, its default, older saved settings, the keyboard payload, the constraints the keyboard page requests, and Apple's sound isolation unit on synthetic noise: that it puts steady noise under the quiet-frame cutoff, keeps a take's length for any frame size, and that capture neither waits for it nor loses audio when it never loads. Nothing below is covered by automated checks: no test opens a microphone, and the simulator proves nothing about one. Use a short nonsensitive phrase and compare **Voice isolation** on and off for each item.

iPhone and iPad app:

1. With the setting on, a take starts as fast as with it off, the waveform moves and the transcript matches quiet, normal and loud speech, with the device held in front of you and lying on a desk. No first or last word is lost. Repeat with the setting off.
2. Soft speech is not trimmed: with the setting on, the 0.002 RMS quiet-frame filter (`PauseFilter`) still passes word onsets and phrase ends, in Live and Batch, on a quiet iPad as well as an iPhone.
3. Background noise (fan, café, music from another device) is removed from the take, and no words are dropped when the noise is loud. Note what happens to a second person talking nearby.
4. A take of several minutes on the oldest available device stays isolated to the end, the device does not get hot, and Live results do not fall behind speech. If background noise returns partway through a take, the effect could not keep up: note the device.
5. Wired, AirPods and car Bluetooth inputs still record, a preferred microphone under **Microphones** is still honored, and music playing before a take resumes afterwards as it did before.
6. A keyboard recording started in the app or with the Shortcut still records in the background and delivers. The nearby phone microphone still delivers a take to the Mac.

iOS keyboard (iOS 26 or later):

7. With the setting on, direct dictation still starts within the usual time, the keyboard meter moves and the result matches, for a cloud Live route, a Batch route and On-device. Repeat with the setting off after saving it in the app.
8. Turning the setting off in the app takes effect on the next take without reopening the keyboard twice, and the keyboard's own model choice behaves as after any other settings change.
9. Soft speech on the keyboard with the setting on: voice processing adds automatic gain, so check that the level does not drop a few seconds into a take and that the meter is neither pinned nor flat.
10. Whether Control Center offers Mic Mode during a keyboard take, and under which app name.

Mac:

11. Time from pressing the shortcut to **Listening** is the same with the setting on and off, for the first take after launch and for later takes. The first word of a held-key take is kept.
12. The last word before releasing the shortcut is kept, in Live and Batch.
13. With a fan, music from another device or typing nearby, the transcript with the setting on has fewer stray words than with it off, and soft speech is still transcribed.
14. Other audio on the Mac keeps its volume while dictating. The start and finish sounds are still audible and are not transcribed.
15. A preferred microphone under **Microphones** is the one captured, with the built-in microphone, a USB microphone and AirPods.
16. Studio recording follows the setting. Meeting recording is unchanged with the setting on or off.
17. Memory in Activity Monitor returns to its earlier level after a take.

## Onboarding checks

`Scripts/test-onboarding.sh` runs the first-use path on a disposable simulator. It checks that setup can be skipped, saved settings survive relaunch, and microphone denial leads to the app Settings action. The test types a placeholder key into the simulator and never contacts a provider. It does not verify permission acceptance, hardware capture, or keyboard settings on a physical iPhone.

For a manual keyboard setup check, open the in-app keyboard guide and follow **Open the Settings app**. Check where Settings opens. If it shows the main list, tap Apps → Yapperly → Keyboards. Enable the extension and, if transcript insertion is desired, Allow Full Access. Return to Yapperly and verify the guide remains usable. This does not change microphone permission.

On 12 December 2026, version 0.2.0 (2) passed all 31 core tests and the disposable iOS 26.5 onboarding test. The latter opened Settings, followed Apps → Yapperly → Keyboards, enabled the simulated keyboard, verified Allow Full Access appeared, left it off, and resumed setup. It verified microphone denial and relaunch. The signed app and extension passed signature and provisioning checks. An in-place update from 0.1.0 (1) was confirmed on the paired phone without resetting permissions. Physical keyboard insertion and the Settings destination on hardware remain unverified.

## Multi-provider build 0.3.0 (3)

On 12 December 2026 the portable Swift suite passed 48 tests on Linux. All 49 tests passed on Mac, including AVFoundation conversion. The iOS simulator exercised the model browser during first use, before entering a key. The signed app and keyboard passed provisioning checks. The paired phone reported 0.3.0 (3) after an in-place installation.

A local AppKit harness sent synthetic modifier events to the Mac shortcut handler. It verified a Right Command tap, a runtime change to Right Option, a held press and release, and ignoring a tap in push-only mode. Physical global shortcuts in a separate app with Accessibility enabled remain to be checked.

Provider tests used mock requests and events. The public Deepgram model endpoint returned STT records with streaming and batch flags. No authenticated OpenAI, Deepgram or xAI audio or catalog requests were made. The earlier Gemini tests predate this release. For manual checks use a short nonsensitive phrase, compare interim and final text and verify the same provider works in batch mode. Choosing a catalog entry does not guarantee access.

## Source checkpoint 0.4 (not yet a published binary)

The current development source contains local speech, media import, history, failed batch retry, Mac meeting capture and insertion improvements, an optional voice keyboard, encrypted nearby phone microphone and writing settings transfer, Live Activities, App Intents and local CLI/MCP. The README identifies which release is available for download.

The follow-up passed 79 tests in the offline Swift 6.2 Linux container and 80 on macOS, including the Apple audio conversion test. CLI checks exercised open-pipe MCP replies, oversized-line recovery and the 64 KiB input boundary. Provider responses were simulated.

On the GitHub Actions macOS runner with Xcode 26.6, [Scripts/verify.sh](https://github.com/okms/Yapperly/actions/runs/49007175334/job/150737414131) passed the Mac Release build and ad hoc signature check, iOS Simulator Debug and iOS Release builds, and extension and plist checks. [XcodeGen 2.49.1](https://github.com/okms/Yapperly/actions/runs/49007096111) reproduced the committed project. The [disposable simulator checks](https://github.com/okms/Yapperly/actions/runs/49007175334/job/150737413816) passed first use, skip, saved setup, denied microphone, history and writing tools.

Physical microphone and meeting capture, cross-app insertion and paste, nearby device pairing, Live Activities and App Intents still need hardware checks. These builds do not establish provider access or distribution signing.

## Voice keyboard build 6

The offline suite passed 76 tests on Linux and 77 on macOS. XcodeGen 2.49.1 regenerated the project. All three Apple builds, signature and extension checks, and both unchanged onboarding UI tests passed. The new language setup sits below the existing provider actions so setup stays reachable after returning from Settings.

A disposable iOS 26.5 simulator host drove the keyboard capture page with a synthetic 1 kHz stream. Swift received signed 16 kHz PCM. Navigation outside the local page was rejected, and stopping removed the web view and stopped the track and callbacks. A separate host check found that WebKit exposed getUserMedia only with the microphone usage description present. The built extension includes this key. These checks do not establish live microphone availability or recognition in a physical keyboard extension.
