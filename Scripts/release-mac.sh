#!/bin/bash
# Sign with the local Xcode account. No signing keys leave the Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
repo=okms/Yapperly
version=${1:?Usage: Scripts/release-mac.sh 0.4.0}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
tag="v$version"
commit=$(git rev-parse HEAD)
git fetch origin main --tags
[[ "$commit" == "$(git rev-parse origin/main)" ]] || { echo "Push main before releasing."; exit 1; }
if git rev-parse --verify --quiet "refs/tags/$tag"; then echo "Tag already exists."; exit 1; fi
team=${DEVELOPMENT_TEAM:-$(security find-identity -v -p codesigning | sed -nE 's/.*Developer ID Application: .*\(([A-Z0-9]{10})\)".*/\1/p' | sort -u)}
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo "Set DEVELOPMENT_TEAM to your signing team."; exit 1; }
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
plutil -create xml1 export.plist
plutil -insert method -string developer-id export.plist
plutil -insert destination -string upload export.plist
plutil -insert teamID -string "$team" export.plist
xcodebuild -exportArchive -archivePath Mac.xcarchive -exportOptionsPlist export.plist \
  -exportPath "$out/upload" -allowProvisioningUpdates
for attempt in {1..40}; do
  if xcodebuild -exportNotarizedApp -archivePath Mac.xcarchive -exportPath "$out/signed-$attempt"; then
    cd "$out/signed-$attempt"
    break
  fi
  sleep 30
done
[[ -d "$app" ]] || { echo "No notarized app returned. Inspect the archive in Xcode."; exit 1; }
codesign --verify --strict --deep "$app"
xcrun stapler validate "$app"
spctl -a -t exec "$app"
archs=$(lipo -archs "$app/Contents/MacOS/Yapperly")
[[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
ditto -c -k --keepParent "$app" Yapperly-macOS.zip
shasum -a 256 Yapperly-macOS.zip > SHA256SUMS
gh release create "$tag" --repo "$repo" --draft --target "$commit" --title "Yapperly $version for Mac" \
  --notes 'Download Yapperly-macOS.zip and move Yapperly to Applications. Signed and notarized for Apple silicon and Intel. Requires macOS 15 or later.' \
  Yapperly-macOS.zip SHA256SUMS
git tag -a "$tag" "$commit" -m "$(cat SHA256SUMS)"
git push origin "refs/tags/$tag"
