# Releasing Yapperly

## Mac

Run `Scripts/release-mac.sh` from a clean, current checkout of merged main on the release Mac. When the shared project version matches the latest published GitHub release, the script opens a draft PR for the next minor version (0.9.3 → 0.10.0), resets patch to zero and increments the shared build base by one. Use `Scripts/release-mac.sh patch` for a hotfix. For a major release, prepare the desired version and build in a reviewed PR manually.

Complete the normal review and merge process, update main, then run `Scripts/release-mac.sh` again. **Any project version ahead of the latest published release proceeds to signing**, including a prepared patch or manual major. A repeat before merge reuses the open PR. Retry a failed build with the same command. If a draft release or tag already exists, inspect it and resume the staged release or rerun the publishing workflow before preparing anything else.

Signing requires the Developer ID Application identity in the Mac keychain. No Xcode account sign-in is needed, so the release also runs while the Mac's screen is locked. Notarization uses an App Store Connect team API key: by default the script reads `app-store-connect.p8`, `key-id` and `issuer-id` from `~/.config/yapperly-testflight`. Set `ASC_KEY_DIR`, or `ASC_KEY_PATH`, `ASC_KEY_ID` and `ASC_ISSUER_ID`, to use another location. Sign in to GitHub CLI with write access first. If several Developer ID teams are installed, set `DEVELOPMENT_TEAM` locally.

The script builds the merged `main` commit in isolation, runs Swift tests, signs an arm64-only archive with Developer ID, notarizes it with `notarytool` and staples the ticket. If Apple rejects it, the script prints the notarization log and stops before anything is staged. It verifies the ticket, signature and arm64-only architecture before staging the ZIP and checksum in a draft GitHub release. It then pushes an annotated version tag containing the checksum.

The tag triggers the **Publish notarized Mac release** workflow. GitHub checks the draft against the tag, verifies the app and publishes it as the latest release. The website always links to the same asset name. Signing keys stay on the build Mac. A bare tag without a matching draft cannot publish an app.

Check the workflow before announcing a release. If a runner fails, inspect the draft and rerun the failed workflow after resolving the problem. To check an existing release without publishing anything, run the workflow manually with its tag, for example `v0.3.1`.

## iPhone and iPad

### One-time GitHub setup

Restrict the GitHub Actions environment `testflight` to the **`main` branch** and **tags** matching `testflight-*`. A ruleset makes `main` accept only squash-merged pull requests that pass the `checks`, `review` and `hold` statuses described in the [contributor guide](https://github.com/okms/Yapperly/blob/main/AGENTS.md#pull-requests). Limit merge access and release tag creation to trusted maintainers. Anyone able to merge to `main` or create a matching tag can change the workflow on that ref. Use a required reviewer if write access is shared.

If App Store Connect shows **Request Access** under Users and Access → Integrations → App Store Connect API, the Account Holder must first [request API access](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/). Once enabled, configure these environment secrets in GitHub before pushing a release tag.

- `APPLE_TEAM_ID` for the app, keyboard and Live Activity
- `ASC_KEY_ID` and `ASC_ISSUER_ID` for a dedicated App Store Connect team API key
- `ASC_PRIVATE_KEY` with the complete multiline contents of its .p8 file
- `DIST_P12_BASE64` with the base64-encoded password-protected Apple Distribution identity and `DIST_P12_PASSWORD` with its password
- `PROFILE_APP_BASE64`, `PROFILE_KEYBOARD_BASE64` and `PROFILE_ACTIVITY_BASE64` with the base64-encoded App Store Connect profiles for the corresponding targets

Use a dedicated Apple Distribution certificate and include it in all three profiles. Renew the certificate and profiles before expiration. CI imports the existing distribution identity into a temporary keychain on the disposable runner before archiving. Both archive and export use manual signing with the same profile UUID for each bundle. The archive runs without App Store Connect credentials or automatic provisioning. Keep a private backup of the encrypted identity outside the repository. The API key authenticates the upload. [Team keys apply across apps](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/). Keep all credentials out of Git. Revoke unused keys.

### Release from main

Merging a pull request with iOS-relevant changes (`App/`, `Keyboard/`, `Widget/`, `Shared/`, `Sources/`, `Config/`, `project.yml`, etc.) into `main` automatically runs **TestFlight** verification on `xcode-27` and uploads a new TestFlight build. Build verification and simulator onboarding run in parallel on separate runners. Both must pass before the upload job can access signing credentials. CI computes a monotonic build number (`CURRENT_PROJECT_VERSION + GITHUB_RUN_NUMBER`) at archive time and verifies all three bundles (`Yapperly.app`, `YapperlyKeyboard.appex`, `YapperlyActivity.appex`) before upload.

In GitHub Actions, **TestFlight → Run workflow** runs verification only by default, or also uploads when **Upload verified build to TestFlight** is enabled on `main`.

To pin an exact build number manually with a tag instead:

1. Increment `CURRENT_PROJECT_VERSION` in `project.yml` (above any build Apple has already accepted). Regenerate with XcodeGen, commit both files and merge them into `main` through a pull request.
2. From a clean checkout of the intended `main` commit, run:

```sh
tag=$(Scripts/testflight-tag.sh) && git tag -a "$tag" -m "$tag" && git push origin "refs/tags/$tag"
```

The tag runs verification again, checks that `main` contains the commit, archives YapperlyPhone and uploads the exact committed version to App Store Connect. A Mac release uses separate `v*` tags. If a tag upload job fails, check Apple's build history before retrying. Never reuse a build number Apple has accepted. For a failure before upload, rerun the failed job if only secrets changed. If a code fix is needed before Apple has received the build, merge the corrected commit into `main` and append a retry suffix to its tag, for example `testflight-0.4.0-15-r2`. The version inside the app stays unchanged.

The runner converts the encrypted PKCS#12 file to a temporary password-protected format compatible with macOS 26/27 before importing it. The original encrypted backup stays unchanged.

For a manual upload, archive YapperlyPhone for a generic iOS device with automatic signing and the same team for all three targets. Use Xcode Organizer → Distribute App → App Store Connect. Keep the committed build number.

### After upload

Check processing and export compliance in TestFlight. Verify the internal group's automatic distribution or add the build manually. Add it to the existing external group and submit for TestFlight review if prompted. Confirm **Testing** for that group before retiring a previous working build. The upload job does not change group assignments, issue public invitations or submit an App Store release.

The phone app declares `ITSAppUsesNonExemptEncryption=false` for the current use of operating-system encryption. Before adding cryptography or a dependency that implements it, reassess the [Apple export requirements](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations) and update the declaration and checks as needed.
