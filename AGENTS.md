# Yapperly contributor guide

- Keep this an independent, MIT-licensed Apple client. Use documented protocols and observable user behavior. Never copy third-party binaries, prompts, source, graphics, or decompiled logic. Keep external investigations outside this repository.
- Start behavior changes with a failing Swift Testing example. Confirm the intended failure, implement the minimum change, then refactor and run the suite. Make small commits by behavior.
- Keep protocol logic in Sources/YapperCore. Keep device APIs, views and entitlements in the app targets. Update docs/spec.md and docs/findings.md when behavior or assumptions change.
- Run `swift test` and both Xcode builds described in README.md. Run `Scripts/test-onboarding.sh` for the fresh-install, skip, saved setup and denied-microphone UI flow. It creates and removes a disposable simulator. Regenerate the committed project with XcodeGen when changing targets or files.
- Never commit keys, personal audio, transcripts, account references or signing settings. Use simulated responses in tests. No real provider calls in automated tests.
- Push finished commits to the public origin at https://github.com/okms/Yapperly.git before handoff. Check the staged diff for private data and keep unrelated work out of your commits.

## Collaboration

Use independent agents for implementation, research, verification and review where parallel work helps. Assign separate paths and test build directories, and stage only owned files. Keep architecture, integration and final verification with the primary agent. Prefer economical models for bounded tasks when available and permitted.

Use `Scripts/verify.sh` for final verification. For simultaneous focused tests use `swift test --scratch-path .build/<task> --filter <test>`. Regenerate icon assets with `bash Art/build-icons.sh` (ImageMagick 7).

Keep catalog filtering separate from protocol routing. Test offline recommendations, capability hints and full search independently. A model appearing in a catalog does not establish access or transcription compatibility.
