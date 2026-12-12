# Yapperly contributor guide

- Keep this an independent, MIT-licensed Apple client. Use documented protocols and observable user behavior. Never copy third-party binaries, prompts, source, graphics, or decompiled logic. Keep external investigations outside this repository.
- Start behavior changes with a failing Swift Testing example. Confirm the intended failure, implement the minimum change, then refactor and run the suite. Make small commits by behavior.
- Keep protocol logic in Sources/YapperCore. Keep device APIs, views and entitlements in the app targets. Update docs/spec.md and docs/findings.md when behavior or assumptions change.
- Run `swift test` and both Xcode builds described in README.md. Regenerate the committed project with XcodeGen when changing targets or files.
- Never commit keys, personal audio, transcripts, account references or signing settings. Use simulated responses in tests. No real provider calls in automated tests.
- Keep changes local unless the owner requests publication.
