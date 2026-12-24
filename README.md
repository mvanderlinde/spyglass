# Spyglass

An iPhone and iPad viewer for [Frigate](https://frigate.video) cameras on your own network.

[App Store](https://apps.apple.com/app/id6851302121) · [Website and help](https://brightharbour.ca/spyglass/) · [Privacy policy](https://brightharbour.ca/spyglass/privacy.html)

SwiftUI, Swift 6, iOS/iPadOS 18 or later (Liquid Glass on 26). No third-party dependencies.

## Status

- [x] **1. Foundation:** server setup, API client, camera list with snapshots
- [x] **2. Live player:** low-latency video with audio and picture-in-picture
- [x] **3. Live wall:** several live cameras at once, with saved layouts
- [x] **4. Playback:** timeline with preview scrubbing
- [x] **5. Polish:** iPad sidebar, accessibility, clearer errors, editing a connection
- [ ] **6. Release:** TestFlight, then the App Store

## Demo

Debug builds have "Try the Demo" on the first screen, which shows four made-up cameras. It's for
testing, and for App Store screenshots that don't show anyone's home. The cameras are drawings
made by `Tools/make-demo-videos.swift`. Release builds leave them out.

## Alarm

Each camera can sound an alarm if it drops out while it's playing live, after a time you
choose. Set it with the bell on the camera's screen. With the device locked, this needs the
camera's sound to be on, because iOS only keeps the app running while it plays audio.

## Talking

Hold the microphone button to talk through a camera's speaker. It appears for cameras that
accept sound (go2rtc shows them with an `audio, sendonly` line). Speech goes to go2rtc's RTSP
port, 8554, unencrypted, so that port has to be open to your network.

## Connecting

| Port | Protocol | Login |
|---|---|---|
| 5000 | HTTP | None. Use only on a trusted network. |
| 8971 | HTTPS | Frigate username and password |

Type just a host name to use port 5000, or add `:8971` for the secure port. If the
certificate is self-signed, the app shows its fingerprint and asks before trusting it.

## Building and testing

Open `Spyglass.xcodeproj` and run the `Spyglass` scheme.

```sh
xcodebuild test -project Spyglass.xcodeproj -scheme Spyglass \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Tests that need a real server are skipped by default. To run them (they only read),
set `TEST_RUNNER_SPYGLASS_SERVER` to its host name, without a port. To check playback
through a login, set `TEST_RUNNER_SPYGLASS_SECURE_SERVER` to
`https://user:password@host:8971`.

To check talking, set `TEST_RUNNER_SPYGLASS_TALK_CAMERA` to a camera's name. It's sent a
second of silence. The talk button is only pressed if `TEST_RUNNER_SPYGLASS_MICROPHONE_BLOCKED` is
set, after blocking it with `xcrun simctl privacy <simulator> revoke microphone
ca.brightharbour.spyglass`.

The UI tests take no screenshots of the cameras unless `TEST_RUNNER_SPYGLASS_SCREENSHOTS` is set.

## Contributing

Bug reports and suggestions are welcome. This is a small project looked after in spare time, so
replies can be slow and not every change will be accepted. Please open an issue before starting
on anything big. Leave passwords, server addresses and pictures from your cameras out of issues.

## Licence

The code is under the [MIT licence](LICENSE). The Spyglass name and app icon aren't part of it: if
you publish your own version, please give it a different name and icon.

Spyglass is an independent app, not made or endorsed by Frigate, Inc. Frigate is a trademark of
Frigate, Inc.
