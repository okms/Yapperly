#!/bin/bash
# Local, offline checks. No signing team or provider credentials required.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
swift test
revision=$(git rev-parse HEAD)
if [[ -n "$(git status --porcelain --untracked-files=normal)" ]]; then revision="$revision*"; fi
build() {
  local name=$1 configuration=$2 platform=$3 folder=$4 signing=$5
  local project=Yapperly.xcodeproj
  grep -q 'BuildableName = "Yapperly.app"' "$project/xcshareddata/xcschemes/$name.xcscheme"
  xcodebuild -quiet -project "$project" -scheme "$name" -configuration "$configuration" \
    -destination "generic/platform=$platform" -derivedDataPath ".build/$folder" "$signing" build
}

build YapperlyMac Release macOS ReleaseMac CODE_SIGN_IDENTITY=-
mac=.build/ReleaseMac/Build/Products/Release/Yapperly.app
[[ "$(lipo -archs "$mac/Contents/MacOS/Yapperly")" == arm64 ]]
[[ "$(lipo -archs "$mac/Contents/PlugIns/YapperlyMacExtras.bundle/Contents/MacOS/YapperlyMacExtras")" == arm64 ]]
codesign --verify --strict --deep "$mac"
test -s "$mac/Contents/Resources/AppIcon.icns"
test "$(plutil -extract YapperBuildChannel raw "$mac/Contents/Info.plist")" = development
test "$(cat "$mac/Contents/Resources/Revision.txt")" = "$revision"
# The privacy manifests belong to the iOS bundles only.
test -z "$(find "$mac" -name PrivacyInfo.xcprivacy)"
build YapperlyPhone Debug 'iOS Simulator' Phone CODE_SIGNING_ALLOWED=NO
build YapperlyPhone Release iOS ReleasePhone CODE_SIGNING_ALLOWED=NO

for folder in .build/Phone/Build/Products/Debug-iphonesimulator .build/ReleasePhone/Build/Products/Release-iphoneos; do
  app="$folder/Yapperly.app"
  test "$(cat "$app/Revision.txt")" = "$revision"
  test "$(plutil -extract YapperBuildChannel raw "$app/Info.plist")" = development
  keyboard="$app/PlugIns/YapperlyKeyboard.appex"
  [[ "$(lipo -archs "$app/Yapperly")" == arm64 ]]
  [[ "$(lipo -archs "$keyboard/YapperlyKeyboard")" == arm64 ]]
  [[ "$(lipo -archs "$app/PlugIns/YapperlyActivity.appex/YapperlyActivity")" == arm64 ]]
  test "$(plutil -extract NSSupportsLiveActivities raw "$app/Info.plist")" = true
  test "$(plutil -extract ITSAppUsesNonExemptEncryption raw "$app/Info.plist")" = false
  plutil -extract NSSpeechRecognitionUsageDescription raw "$app/Info.plist" >/dev/null
  plutil -extract NSBonjourServices.0 raw "$app/Info.plist" >/dev/null
  plutil -lint "$app/Settings.bundle/Root.plist" >/dev/null
  test "$(plutil -extract NSExtension.NSExtensionAttributes.RequestsOpenAccess raw "$keyboard/Info.plist")" = true
  plutil -extract NSMicrophoneUsageDescription raw "$app/Info.plist" >/dev/null
  group=$(plutil -extract SharedGroup raw "$app/Info.plist")
  test "$group" = "$(plutil -extract SharedGroup raw "$keyboard/Info.plist")"
  test "$group" != '$(SHARED_GROUP)'
  for bundle in "$app" "$keyboard" "$app/PlugIns/YapperlyActivity.appex"; do
    manifest="$bundle/PrivacyInfo.xcprivacy"
    plutil -lint "$manifest" >/dev/null
    test "$(plutil -extract NSPrivacyTracking raw "$manifest")" = false
    plutil -extract NSPrivacyAccessedAPITypes json -o /dev/null "$manifest"
    plutil -extract NSPrivacyCollectedDataTypes json -o /dev/null "$manifest"
  done
done
echo 'Core tests, Mac signature, Apple builds, keyboard embedding and privacy manifests passed.'
