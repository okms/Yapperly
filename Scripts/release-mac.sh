#!/bin/bash
# Sign with the local Developer ID identity and notarize with an App Store Connect API key.
# No signing keys leave the Mac, and no Xcode account sign-in is needed.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
repo=okms/Yapperly
version=${1:?Usage: Scripts/release-mac.sh 0.4.0}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
tag="v$version"
commit=$(git rev-parse HEAD)
git fetch origin main --tags
[[ "$commit" == "$(git rev-parse origin/main)" ]] || { echo "Release from the merged origin/main commit."; exit 1; }
if git rev-parse --verify --quiet "refs/tags/$tag"; then echo "Tag already exists."; exit 1; fi
team=${DEVELOPMENT_TEAM:-$(security find-identity -v -p codesigning | sed -nE 's/.*Developer ID Application: .*\(([A-Z0-9]{10})\)".*/\1/p' | sort -u)}
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo "Set DEVELOPMENT_TEAM to your signing team."; exit 1; }
# The key directory holds app-store-connect.p8, key-id and issuer-id. Each can be overridden.
key_dir=${ASC_KEY_DIR:-$HOME/.config/yapperly-testflight}
key_path=${ASC_KEY_PATH:-$key_dir/app-store-connect.p8}
key_id=${ASC_KEY_ID:-$(tr -d '[:space:]' < "$key_dir/key-id" 2>/dev/null || true)}
issuer=${ASC_ISSUER_ID:-$(tr -d '[:space:]' < "$key_dir/issuer-id" 2>/dev/null || true)}
[[ -r "$key_path" && "$key_id" =~ ^[A-Z0-9]{10}$ && "$issuer" =~ ^[0-9a-f-]{36}$ ]] || {
  echo "Set ASC_KEY_DIR, or ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID, to an App Store Connect API key."
  exit 1
}
notary=(--key "$key_path" --key-id "$key_id" --issuer "$issuer")
mkdir -p .build
out=$(mktemp -d "$PWD/.build/release-$version.XXXXXX")
echo "Release workspace: $out"
mkdir "$out/src"
git archive "$commit" | tar -x -C "$out/src"
cd "$out/src"
swift test
xcodebuild -quiet -project Yapperly.xcodeproj -scheme YapperlyMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$out/build" \
  -archivePath "$out/Mac.xcarchive" DEVELOPMENT_TEAM="$team" YAPPER_REVISION="$commit" YAPPER_BUILD_CHANNEL=public -allowProvisioningUpdates archive
cd "$out"
app=Yapperly.app
info="Mac.xcarchive/Products/Applications/$app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleShortVersionString raw "$info")" == "$version" ]] || { echo "Version mismatch."; exit 1; }
[[ "$(plutil -extract YapperBuildChannel raw "$info")" == public ]]
[[ "$(cat "$(dirname "$info")/Resources/Revision.txt")" == "$commit" ]]
# The app has no entitlements that need a provisioning profile, so it exports without an account.
plutil -create xml1 export.plist
plutil -insert method -string developer-id export.plist
plutil -insert destination -string export export.plist
plutil -insert teamID -string "$team" export.plist
plutil -insert signingStyle -string manual export.plist
plutil -insert signingCertificate -string "Developer ID Application" export.plist
xcodebuild -exportArchive -archivePath Mac.xcarchive -exportOptionsPlist export.plist -exportPath "$out/signed"
cd "$out/signed"
ditto -c -k --keepParent "$app" notarize.zip
xcrun notarytool submit notarize.zip "${notary[@]}" --wait --timeout 1h --output-format json > notary.json || true
submission=$(plutil -extract id raw notary.json 2>/dev/null || true)
if [[ "$(plutil -extract status raw notary.json 2>/dev/null)" != Accepted ]]; then
  cat notary.json
  [[ -z "$submission" ]] || xcrun notarytool log "$submission" "${notary[@]}"
  echo "Notarization was not accepted."
  exit 1
fi
echo "Notarization accepted: $submission"
rm notarize.zip
xcrun stapler staple "$app"
codesign --verify --strict --deep "$app"
xcrun stapler validate "$app"
spctl -a -t exec "$app"
archs=$(lipo -archs "$app/Contents/MacOS/Yapperly")
[[ "$archs" == arm64 ]]
[[ "$(lipo -archs "$app/Contents/PlugIns/YapperlyMacExtras.bundle/Contents/MacOS/YapperlyMacExtras")" == arm64 ]]
ditto -c -k --keepParent "$app" Yapperly-macOS.zip
shasum -a 256 Yapperly-macOS.zip > SHA256SUMS
gh release create "$tag" --repo "$repo" --draft --target "$commit" --title "Yapperly $version for Mac" \
  --notes 'Download Yapperly-macOS.zip and move Yapperly to Applications. Signed and notarized for Apple silicon. Requires macOS 15 or later.' \
  Yapperly-macOS.zip SHA256SUMS
git tag -a "$tag" "$commit" -m "$(cat SHA256SUMS)"
git push origin "refs/tags/$tag"
