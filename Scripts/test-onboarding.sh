#!/bin/bash
# A new simulator ensures the denial test never alters a personal permission or key.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
device="${DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro}"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-version)
runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json,sys
device=sys.argv[1]
ver=lambda s:tuple(map(int,s.split(".")))
sdk=ver(sys.argv[2])
r=[r for r in json.load(sys.stdin)["runtimes"]
   if r["isAvailable"] and "SimRuntime.iOS-" in r["identifier"]
   and any(d["identifier"]==device for d in r.get("supportedDeviceTypes",[]))]
matching=[x for x in r if ver(x["version"])<=sdk] or r
print(max(matching,key=lambda x:ver(x["version"]))["identifier"])' "$device" "$sdk")
sim=$(xcrun simctl create YapperlyConsentTest "$device" "$runtime")
trap 'xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true; xcrun simctl delete "$sim"' EXIT
xcrun simctl boot "$sim"
xcodebuild -quiet -project Yapperly.xcodeproj -scheme Onboarding \
  -destination "platform=iOS Simulator,id=$sim" -derivedDataPath ".build/UITest-${DEVICE_TYPE:-phone}" \
  -parallel-testing-enabled NO YAPPER_PREFIX=org.yapperly.qa "$@" test
