#!/bin/bash
# Sign with the local Developer ID identity and notarize with an App Store Connect API key.
# No signing keys leave the Mac, and no Xcode account sign-in is needed.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
repo=okms/Yapperly
usage() { echo "Usage: Scripts/release-mac.sh [minor|patch|prepared-version]" >&2; exit 2; }
[[ $# -le 1 ]] || usage
mode=${1:-minor}
commit=$(git rev-parse HEAD)
git fetch origin main --tags
[[ "$commit" == "$(git rev-parse origin/main)" ]] || { echo "Release from the merged origin/main commit."; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "Use a clean checkout."; exit 1; }
baseline=$(Scripts/testflight-tag.sh)
current=$(awk '$1=="MARKETING_VERSION:" {print $2}' project.yml)
latest=$(gh release view --repo "$repo" --json tagName --jq .tagName)
[[ $latest == v* ]] || exit 1
# An explicit version is only valid for an already prepared release.
if [[ $mode == "$current" && $current != "${latest#v}" ]]; then mode=minor; fi
[[ $mode == minor || $mode == patch ]] || usage
version=$(bash Scripts/release-version.sh "${latest#v}" "$current" "$mode")
tag="v$version"
if git rev-parse --verify --quiet "refs/tags/$tag"; then echo "Tag already exists."; exit 1; fi
releases=$(gh api --paginate "repos/$repo/releases" --jq '.[].tag_name')
if grep -Fxq "$tag" <<< "$releases"; then
  echo "Release $tag already staged. Inspect the existing release before continuing."
  exit 1
fi
if [[ $version != "$current" ]]; then
  branch="release/$tag"
  existing=$(gh pr list --repo "$repo" --base main --head "$branch" --json url --jq '.[].url')
  if [[ -n $existing ]]; then
    echo "Pending version PR: $existing"
    exit 0
  fi
  work=$(mktemp -d)
  git worktree add --detach "$work" "$commit"
  trap 'git worktree remove --force "$work"' EXIT
  (
    cd "$work"
    project=Yapperly.xcodeproj/project.pbxproj
    build=$((${baseline##*-} + 1))
    sed -E -i.bak "s/MARKETING_VERSION: [0-9.]+/MARKETING_VERSION: $version/;s/CURRENT_PROJECT_VERSION: [0-9]+/CURRENT_PROJECT_VERSION: $build/" project.yml
    sed -E -i.bak "s/MARKETING_VERSION = [0-9.]+;/MARKETING_VERSION = $version;/;s/CURRENT_PROJECT_VERSION = [0-9]+;/CURRENT_PROJECT_VERSION = $build;/" "$project"
    rm project.yml.bak "$project.bak"
    Scripts/testflight-tag.sh "testflight-$version-$build" >/dev/null
    git diff --check
    git commit -m "Prepare Mac release $tag" -- project.yml "$project"
    # A previous attempt may have pushed successfully before PR creation failed.
    remote=$(git ls-remote --heads origin "refs/heads/$branch")
    if [[ -n $remote ]]; then
      git fetch origin "refs/heads/$branch"
      git diff --exit-code --quiet HEAD FETCH_HEAD || { echo "Existing release branch differs."; exit 1; }
    else
      git push origin "HEAD:refs/heads/$branch"
    fi
  )
  gh pr create --repo "$repo" --draft --base main --head "$branch" --title "Prepare Mac release $tag" --body "## Problem and fix
The requested Mac release needs a new version after $latest. Set the shared marketing version to $version and increment the build base.

## Verification
Checked Xcode and project.yml version agreement. Complete independent review and required checks before merge.

## Before merge
- [x] Version metadata only, with no private data or signing changes
- [x] No behavior or documentation changes
- [x] No owner decision required"
  echo "After review and merge, rerun from updated main to publish $tag."
  exit 0
fi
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
