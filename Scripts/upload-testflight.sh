#!/bin/bash
# Run only on a disposable macOS runner.
set -euo pipefail
umask 077
: "${APPLE_TEAM_ID:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_PRIVATE_KEY:?}"
# Keep distribution secrets out of the environment of the build and its subprocesses.
: "${DIST_P12_BASE64:?}" "${DIST_P12_PASSWORD:?}" "${PROFILE_APP_BASE64:?}" "${PROFILE_KEYBOARD_BASE64:?}" "${PROFILE_ACTIVITY_BASE64:?}"
export -n DIST_P12_BASE64 DIST_P12_PASSWORD PROFILE_APP_BASE64 PROFILE_KEYBOARD_BASE64 PROFILE_ACTIVITY_BASE64
expected_version=$(awk '$1=="MARKETING_VERSION:" {print $2}' project.yml)
base_build=$(awk '$1=="CURRENT_PROJECT_VERSION:" {print $2}' project.yml)
if [[ "${GITHUB_REF_TYPE:-}" == tag ]]; then
  release_tag=$(Scripts/testflight-tag.sh "$GITHUB_REF_NAME")
  expected_build="$base_build"
else
  Scripts/testflight-tag.sh >/dev/null
  : "${GITHUB_RUN_NUMBER:?}"
  [[ "$GITHUB_RUN_NUMBER" =~ ^[1-9][0-9]*$ ]]
  expected_build=$((base_build + GITHUB_RUN_NUMBER))
  release_tag="testflight-$expected_version-$expected_build"
fi
echo "Archiving and uploading Yapperly $expected_version ($expected_build)"
work=$(mktemp -d "${RUNNER_TEMP:?}/testflight.XXXXXXXX")
keychain="$work/signing.keychain-db"
cleanup() {
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
export -n ASC_PRIVATE_KEY
password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 1800 "$keychain"
security unlock-keychain -p "$password" "$keychain"
printf '%s' "$DIST_P12_BASE64" | base64 -D > "$work/signing.p12"
import_password=$(openssl rand -hex 32)
DIST_P12_PASSWORD="$DIST_P12_PASSWORD" IMPORT_PASSWORD="$import_password" \
  Scripts/prepare-p12.sh "$work/signing.p12" "$work/import.p12"
unset DIST_P12_BASE64 DIST_P12_PASSWORD
security import "$work/import.p12" -k "$keychain" -P "$import_password" -T /usr/bin/codesign >/dev/null
unset import_password
rm -f "$work/signing.p12" "$work/import.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain" "$HOME/Library/Keychains/login.keychain-db"

profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profiles"
for target in APP KEYBOARD ACTIVITY; do
  var="PROFILE_${target}_BASE64"
  printf '%s' "${!var}" | base64 -D > "$work/$target.mobileprovision"
  security cms -D -i "$work/$target.mobileprovision" > "$work/$target.plist"
done
options="$work/ExportOptions.plist"
python3 Scripts/testflight-export.py "$work"/{APP,KEYBOARD,ACTIVITY}.plist > "$options"
for target in APP KEYBOARD ACTIVITY; do
  uuid=$(plutil -extract UUID raw "$work/$target.plist")
  [[ "$uuid" =~ ^[0-9A-Fa-f-]{36}$ ]]
  cp "$work/$target.mobileprovision" "$profiles/$uuid.mobileprovision"
done

# Use the same validated bundle-to-profile mapping for archive and export.
# TARGET_NAME expands separately for the phone app and each embedded extension.
profile_for() {
  /usr/libexec/PlistBuddy -c "Print :provisioningProfiles:$1" "$options"
}
archive="$work/Yapperly.xcarchive"
xcodebuild -quiet -project Yapperly.xcodeproj -scheme YapperlyPhone \
  -configuration Release -destination 'generic/platform=iOS' -archivePath "$archive" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Distribution" \
  'PROVISIONING_PROFILE_SPECIFIER=$(PROFILE_$(TARGET_NAME))' \
  "PROFILE_YapperlyPhone=$(profile_for org.yapperly.Yapperly)" \
  "PROFILE_YapperlyKeyboard=$(profile_for org.yapperly.Yapperly.Keyboard)" \
  "PROFILE_YapperlyActivity=$(profile_for org.yapperly.Yapperly.Activity)" \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" CURRENT_PROJECT_VERSION="$expected_build" YAPPER_BUILD_CHANNEL=testflight archive
app="$archive/Products/Applications/Yapperly.app"
[[ "$(plutil -extract YapperBuildChannel raw "$app/Info.plist")" == testflight ]]
[[ "$(cat "$app/Revision.txt")" == "$(git rev-parse HEAD)" ]]
for bundle in "$app" "$app"/PlugIns/*.appex; do
  version=$(plutil -extract CFBundleShortVersionString raw "$bundle/Info.plist")
  build=$(plutil -extract CFBundleVersion raw "$bundle/Info.plist")
  [[ "testflight-$version-$build" == "$release_tag" ]]
done
key="$work/AuthKey_$ASC_KEY_ID.p8"
printf '%s\n' "$ASC_PRIVATE_KEY" > "$key"
unset ASC_PRIVATE_KEY
auth=(-authenticationKeyPath "$key"
      -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
  -exportPath "$work/export" "${auth[@]}"
