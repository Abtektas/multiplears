<img src="assets/icon.svg" width="96" alt="">

# Multiplears

Plays your Mac's audio on two or more Bluetooth headphones at once. A small menu bar app, with no driver to install.

<img src="docs/menu.png" width="668" alt="The menu before and while sharing with two pairs of headphones">

> **Early version.** The audio engine has played on two pairs of AirPods through the command-line tool. The menu bar app is newer: its functions were tested on one Mac with macOS 27.3, but not yet with two real pairs of headphones. In particular, nobody has checked by ear that sound is not doubled there. Start with a low volume, and please report what you find.

## Install

You need a Mac with Apple silicon and macOS 14.4 or later.

1. Download `Multiplears.zip` from the [releases](https://github.com/Abtektas/multiplears/releases), unpack it and open the app. macOS warns that it cannot check the app, because it is not notarized by Apple.
2. Close the warning. Go to System Settings > Privacy & Security, scroll down and choose **Open Anyway**. On macOS 14 you can also Control-click the app and choose **Open**.
3. macOS asks for the system audio permission when you share for the first time.

If you prefer to build it yourself, install Xcode, clone the repository with git and run:

```bash
./scripts/build-app.sh
open dist/Multiplears.app
```

## Use

Connect two pairs of headphones over Bluetooth and wear at least one earbud of each. Turn the volume of both down in the menu. Then choose **Share audio**, or **Multiplears** in the macOS sound list. Choosing another output stops sharing.

- **Who hears it:** every Bluetooth output that is connected when you start takes part, also a Bluetooth speaker. One that connects later joins when you tick it. With more than two you can untick some in the menu.
- **Volume:** each pair has its own slider. While Multiplears is selected, the volume keys change all pairs together.
- **Disconnects:** if all headphones disconnect, other apps stay muted until a pair returns or you stop sharing. Nothing plays from the Mac's speakers by surprise.
- **Microphone:** if a Bluetooth microphone is the system input, sharing switches to the Mac's built-in microphone and goes back when it stops. Headphones play with call quality while their microphone is in use.
- **Sleep:** sharing goes on when headphones are back 30 seconds after the Mac wakes. Otherwise it ends.
- **Delay:** if one pair lags behind, delay the other one under **Options**.

## Command line

```bash
swift build -c release
.build/release/multiplears list
.build/release/multiplears play --device "First AirPods" --device "Second AirPods" --gain 0.3
```

`--gain` and `--delay` apply to the `--device` before them. `--gain` defaults to 1, the full source level. While it plays you can type `gain 1 0.5`, `delay 2 80`, `status`, or `quit`. `--source tone` plays a test tone and needs no permission.

macOS gives the system audio permission to the app that runs the command, such as Terminal. It then covers every program started from there, so turn it off again when you no longer need it. You find it under System Settings > Privacy & Security > Screen & System Audio Recording.

## How it works

A Core Audio process tap captures what other apps play and mutes their own output. Each pair of headphones gets its own buffer, resampler, volume and delay, because no two devices run on exactly the same clock. The entry in the sound list is a Multi-Output Device that the app creates while it runs.

`swift test` covers the audio core, which also builds on Linux. `./scripts/check-privacy.sh` looks for personal data before you publish.

## Privacy

The app holds at most a few seconds of captured audio, only in memory and only while you share. It is never recorded, stored, or sent. The program has no network code and no telemetry.

The app keeps your choice, volume and delay for each device in its preferences on this Mac, stored under the device's identifier. For Bluetooth devices that identifier contains the hardware address. `defaults delete com.abtektas.multiplears` removes them.

## License

[MIT](LICENSE). Adapted code is credited in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Report security problems as described in [SECURITY.md](SECURITY.md).

This project is not affiliated with, sponsored by, or approved by Apple Inc. AirPods and Mac are trademarks of Apple Inc., registered in the U.S. and other countries and regions.
