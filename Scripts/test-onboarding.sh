#!/bin/bash
# A new simulator ensures the denial test never alters a personal permission or key.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json,sys
r=[r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and "SimRuntime.iOS-" in r["identifier"]]
print(max(r,key=lambda x:tuple(map(int,x["version"].split("."))))["identifier"])')
sim=$(xcrun simctl create YapperlyConsentTest "${DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro}" "$runtime")
trap 'xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true; xcrun simctl delete "$sim"' EXIT
xcrun simctl boot "$sim"
xcodebuild -quiet -project Yapperly.xcodeproj -scheme Onboarding \
  -destination "platform=iOS Simulator,id=$sim" -derivedDataPath ".build/UITest-${DEVICE_TYPE:-phone}" \
  -parallel-testing-enabled NO YAPPER_PREFIX=org.yapperly.qa "$@" test
