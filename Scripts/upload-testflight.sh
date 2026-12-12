#!/bin/bash
# Run only on a disposable macOS runner. Xcode may provision signing assets.
set -euo pipefail
umask 077
: "${APPLE_TEAM_ID:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_PRIVATE_KEY:?}"
work=$(mktemp -d "${RUNNER_TEMP:?}/testflight.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
key="$work/AuthKey_$ASC_KEY_ID.p8"
printf '%s\n' "$ASC_PRIVATE_KEY" > "$key"
unset ASC_PRIVATE_KEY
auth=(-allowProvisioningUpdates -authenticationKeyPath "$key"
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
archive="$work/Yapperly.xcarchive"
xcodebuild -quiet -project Yapperly.xcodeproj -scheme YapperlyPhone \
  -configuration Release -destination 'generic/platform=iOS' -archivePath "$archive" \
  "${auth[@]}" DEVELOPMENT_TEAM="$APPLE_TEAM_ID" archive
app="$archive/Products/Applications/Yapperly.app"
for bundle in "$app" "$app"/PlugIns/*.appex; do
  version=$(plutil -extract CFBundleShortVersionString raw "$bundle/Info.plist")
  build=$(plutil -extract CFBundleVersion raw "$bundle/Info.plist")
  [[ "testflight-$version-$build" == "$GITHUB_REF_NAME" ]]
done
options="$work/ExportOptions.plist"
plutil -create xml1 "$options"
plutil -insert method -string app-store-connect "$options"
plutil -insert destination -string upload "$options"
plutil -insert teamID -string "$APPLE_TEAM_ID" "$options"
plutil -insert signingStyle -string automatic "$options"
plutil -insert manageAppVersionAndBuildNumber -bool NO "$options"
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
  -exportPath "$work/export" "${auth[@]}"
