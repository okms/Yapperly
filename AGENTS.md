# Yapperly contributor guide

- Keep this an independent, MIT-licensed Apple client. Use documented protocols and observable user behavior. Never copy third-party binaries, prompts, source, graphics, or decompiled logic. Keep external investigations outside this repository.
- Start behavior changes with a failing Swift Testing example. Confirm the intended failure, implement the minimum change, then refactor and run the suite. Make small commits by behavior.
- Keep protocol logic in Sources/YapperCore. Keep device APIs, views and entitlements in the app targets. Update docs/spec.md and docs/findings.md when behavior or assumptions change.
- Before pushing, run `swift test` and both Xcode builds described in README.md where your machine can. Run `Scripts/test-onboarding.sh` for the fresh-install, skip, saved setup and denied-microphone UI flow. It creates and removes a disposable simulator. Regenerate the committed project with XcodeGen when changing targets or files.
- Never commit keys, personal audio, transcripts, account references or signing settings. Use simulated responses in tests. No real provider calls in automated tests.
- Land every feature and bugfix through a pull request to the public origin at https://github.com/okms/Yapperly.git, as described below. Never push to `main`. Check the staged diff for private data and keep unrelated work out of your commits.

## Pull requests

- Work in your own worktree on a branch cut from `origin/main`. Never commit in another thread's worktree or branch.
- Open one pull request per feature or bugfix against `main`, ready for review rather than draft. Lead the description with the problem, then the fix and how you verified it. Keep each experiment or milestone in its own branch and pull request, so it can be reviewed, merged or dropped alone. Stack a dependent change on its parent's branch as its own pull request and merge the stack bottom-up. Rebase the child when its parent changes. `checks` runs only for pull requests against `main`, so once the parent has merged, rebase the child onto `origin/main` and push to get `checks` and a new `review`. Never retarget a child to `main` while its parent is unmerged.
- Three required statuses on the head commit gate the merge, and every review thread must be resolved. Read the statuses with `gh pr checks`. Resolve a thread only after fixing it or answering it in writing, and leave threads the user opened for the user to resolve.
  - `checks`: the **PR checks** workflow runs `Scripts/verify.sh` and `Scripts/test-onboarding.sh` on GitHub's macOS runners. Documentation-only changes skip the Apple jobs. Local and remote Mac runs give faster feedback but don't count.
  - `review`: an independent review of that commit by an agent context that wrote none of it. Give the reviewer the diff and the request, not your conclusions. Record the verdict with `Scripts/review-status.sh`, which posts the report on the pull request. The report is public, so keep local paths, account references and transcripts out of it. Check each finding against the source, then make the smallest fix or answer it in writing. A new push needs a new review of what changed. If blocking findings remain after three rounds, label the pull request `needs-user`.
  - `hold`: fails while the pull request is labeled `needs-user`.
- Update docs/spec.md and docs/findings.md in the same pull request as the behavior they describe. Fill in the pull request template.
- Rebase onto `origin/main` when the branch conflicts or `main` has changed files the pull request touches. Force-push only your own branch, with `--force-with-lease`.
- Once all three are green and every thread is resolved, an agent may merge without waiting for the user. Use `gh pr merge --squash`, never `--admin`. Add `--auto` to arm the merge while a status is still pending. `main` accepts only squash merges, and GitHub deletes the branch. Confirm that GitHub shows the pull request as merged before you report it done. Remove your worktree and local branch when the thread is done.
- Label the pull request `needs-user`, say what to decide and stop when the change touches signing, entitlements, secrets, licensing, the pull request workflows, `Scripts/review-status.sh` or the rulesets, or adds product behavior, unless the user explicitly asked for that specific change. State the request in the pull request description. Only the user removes the label.
- Merging iOS-relevant changes into `main` runs the TestFlight workflow, which verifies again and uploads them. If `main` turns red, fix it through a new pull request before merging anything else.
- Releases stay outside this flow. The user, or an agent the user asks, pushes `v*` and `testflight-*` tags from a merged `main` commit as docs/distribution.md describes. Never tag unmerged work.

## Collaboration

One primary agent coordinates each pull request. It owns the design, the integration, every push, final verification and the merge. Use independent agents for implementation, research, verification and review where parallel work helps. Assign separate paths and test build directories, and stage only owned files.

Default model roles: the thread's own model coordinates, Claude Fable unless the user chose another. The local models, Espresso first, do the parallel work, such as bounded research, audits, drafts and focused implementation. DeepSeek Flash, not Pro, takes over when the local models are busy or unavailable, or when a task needs deeper reasoning. Gemini Neon at high thought level reviews, in a fresh context. Use Claude Fable in a fresh context where the user named it for your thread or Neon is unavailable. Give a worker one bounded task with exact file names, and check its claims against the source before relying on them. Without these models, keep the same split between coordinator, workers and a separate reviewer.

Use `Scripts/verify.sh` for final verification. For simultaneous focused tests use `swift test --scratch-path .build/<task> --filter <test>`. Regenerate icon assets with `bash Art/build-icons.sh` (ImageMagick 7).

Keep catalog filtering separate from protocol routing. Test offline recommendations, capability hints and full search independently. A model appearing in a catalog does not establish access or transcription compatibility.
