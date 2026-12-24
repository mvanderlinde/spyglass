#!/bin/zsh
# Makes the App Store pictures from the demo's drawn cameras, in build/store. Takes about 5 minutes.
# The simulators' saved server is forgotten along the way.
set -e
cd ${0:h}/..
out=build/store
work=$(mktemp -d)
trap 'rm -rf $work' EXIT

# The recordings follow the real clock, so use whichever time zone makes it morning.
hour=$(( ($(date -u +%-H) + 14) % 24 ))
if (( hour > 12 )); then zone="Etc/GMT-$(( 24 - hour ))"
elif (( hour > 0 )); then zone="Etc/GMT+$hour"
else zone="Etc/GMT"; fi

xcodebuild build-for-testing -quiet -project Spyglass.xcodeproj -scheme Spyglass \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build ARCHS=arm64
swiftc Tools/frame-store-images.swift -o $work/frame

# One at a time: two simulators playing video can overload a Mac.
for pair in "iphone-medium:iPhone 17 Pro" "iphone-large:iPhone 17 Pro Max" "ipad-13:iPad Pro 13-inch (M5)"; do
  name=${pair%%:*} device=${pair#*:}
  xcrun simctl boot $device 2>/dev/null || true
  xcrun simctl bootstatus $device >/dev/null
  xcrun simctl status_bar $device override --time "10:$(date +%M)" --batteryState discharging \
    --batteryLevel 100 --wifiBars 3 --cellularMode notSupported
  TEST_RUNNER_SPYGLASS_STORE_ZONE=$zone xcodebuild test-without-building -quiet \
    -xctestrun build/Build/Products/*.xctestrun(om[1]) \
    -destination "platform=iOS Simulator,name=$device" -parallel-testing-enabled NO \
    -resultBundlePath $work/$name.xcresult \
    -only-testing:SpyglassUITests/SetupFlowTests/testStorePictures
  xcrun simctl status_bar $device clear
  xcrun simctl shutdown $device
  xcrun xcresulttool export attachments --path $work/$name.xcresult --output-path $work/$name >/dev/null
  python3 -I - $work/$name <<'P'
import json, os, sys
folder = sys.argv[1]
for test in json.load(open(folder + "/manifest.json")):
    for item in test["attachments"]:
        name = item["suggestedHumanReadableName"].split("_")[0]
        if name.startswith("s") and name[2:3] == "-":
            os.replace(f"{folder}/{item['exportedFileName']}", f"{folder}/{name}.png")
P
  $work/frame $work/$name $out/$name
done
echo "Saved in $out"
