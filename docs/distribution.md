# Releasing Yapperly

## Mac

From a Mac signed in to Xcode with Developer ID signing available, run `Scripts/release-mac.sh 0.4.0` with the actual version in the committed Xcode project. Sign in to GitHub CLI with write access first. If several Developer ID teams are installed, set `DEVELOPMENT_TEAM` locally.

The script builds the pushed main commit in isolation, runs Swift tests, signs a universal archive, submits it to Apple and waits for the notarized app. It verifies the ticket, signature and architectures before staging the ZIP and checksum in a draft GitHub release. It then pushes an annotated version tag containing the checksum.

The tag triggers the **Publish notarized Mac release** workflow. GitHub checks the draft against the tag, verifies the app and publishes it as the latest release. The website always links to the same asset name. Signing keys stay on the build Mac. A bare tag without a matching draft cannot publish an app.

Check the workflow before announcing a release. If a runner fails, inspect the draft and rerun the failed workflow after resolving the problem. To check an existing release without publishing anything, run the workflow manually with its tag, for example `v0.3.1`.

## iPhone and iPad

Increment the build number for each upload. Archive YapperlyPhone for a generic iOS device with automatic signing and the same team for the app and its extensions. Use Xcode Organizer → Distribute App → App Store Connect. Check the processed build in TestFlight for compliance questions and assign it to a test group. For a public beta, complete the beta details and Apple review before enabling a public invitation link. Test the link before adding it to the website. Keep credentials and review contact details out of Git.
