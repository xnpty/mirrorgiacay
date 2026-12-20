<p align="center"><strong>Copyright © 2026 xnpty</strong></p>

<p align="center">
  <img src="mirrorgiacay/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" alt="" width="104">
</p>

<h1 align="center">mirrorgiacay</h1>

<p align="center"><strong>English</strong> · <a href="README.vi.md">Tiếng Việt</a></p>

<p align="center">
  Mirror and control your iPhone from your Mac over Wi-Fi or USB.<br>
  <b>macOS 13+</b> · Intel <code>x86_64</code> · Apple silicon <code>arm64</code>
</p>

<p align="center">
  <strong><a href="https://github.com/xnpty/mirrorgiacay/releases/download/v1.0.0/mirrorgiacay-1.0.0.dmg">Download mirrorgiacay 1.0.0 for Mac</a></strong>
  · <a href="https://github.com/xnpty/mirrorgiacay/releases/tag/v1.0.0">Release notes</a>
</p>

## About

- **Watch and listen on your Mac.** AirPlay carries H.264 video and audio over Wi-Fi. On Intel, the CPU decodes video at up to 1920 pixels on the long edge, depending on the source.
- **Click, swipe and type.** Click to tap, drag to swipe, or hold for a long press. Type with your Mac keyboard or compose text with accents and emoji.
- **Rotate with your iPhone.** The window turns between portrait and landscape. Move the pointer to the top edge to reveal the controls outside the picture.
- **Choose the sharpness.** Adjust the picture under **View → Sharpness**. If a frame is damaged, the last complete frame stays visible until playback resumes.

## Install from the DMG

1. Download **mirrorgiacay-1.0.0.dmg** from the link above and open it.
2. Drag **mirrorgiacay** into **Applications**.
3. Close the installer window, eject the disk image and open **mirrorgiacay** from Applications.

Version 1.0.0 is signed with an Apple Development certificate and has not been notarized by Apple. macOS may show a warning or block the app. You can compare the file’s SHA-256 checksum with the release notes before installing.

**mirrorgiacay → About mirrorgiacay** opens in English by default. Select **Tiếng Việt** there to see the Vietnamese description and open the Vietnamese guide. The window remembers your choice.

## Build from source

Install the full macOS development tools with `xcodebuild` and `swiftc`, plus `nasm`. The first build downloads the required libraries.

```sh
git clone https://github.com/xnpty/mirrorgiacay.git
cd mirrorgiacay
./scripts/build-native.sh --install
open ~/Applications/mirrorgiacay.app
```

Source builds use a local signature. If an app with the same bundle identifier is already installed in this location, the script backs it up under `build/Previous.noindex/`. Run `./scripts/build-native.sh` to build without installing.

## Connect

### Wi-Fi

1. Unlock your iPhone and connect both devices to the same Wi-Fi network.
2. Select **Start AirPlay** or press **⌘5** on the Mac. Allow local network access when prompted.
3. On your iPhone, open **Control Center → Screen Mirroring**. Select the **mirrorgiacay-…** name shown on your Mac. If prompted, enter the code from the Mac on your iPhone.

Mouse and keyboard control require a trusted Mac, Developer Mode on the iPhone and Wi-Fi pairing. If you have never paired the devices, connect once over USB and tap **Trust**. Direct control requires the iPhone to be unlocked.

### USB

Select **Not Now → Connect with USB**, plug in the cable and unlock your iPhone. macOS may request camera permission for the picture and microphone permission for audio.

## Shortcuts

| Keys | Action |
| --- | --- |
| ⌘1 / ⌘2 | Home Screen / App Switcher |
| ⌘3 / ⌘4 | Search / Control Center |
| ⌘5 / ⌥⌘5 | Open / stop the AirPlay receiver |
| ⌘K | Toggle control |
| ⌘T | Compose text for your iPhone |
| ⌘R | Reconnect |
| ⌘S | Save a screenshot to the desktop |

If direct typing is unavailable, press **⌘T**, enter your text and press **⌘Return**. Then press and hold the text field on your iPhone and select **Paste**. This replaces the contents of the iPhone clipboard.

## Troubleshooting

- **Slow picture or no sound on Wi-Fi.** Press **⌘5** and check that your iPhone has selected the matching receiver name. Compatibility mode uses still images and carries no audio.
- **Disconnected.** The receiver stays available for three minutes after the iPhone ends a session. Select it again on your iPhone. After three minutes, press **⌘5** to start the receiver again.
- **Receiver missing.** Check local network permission, incoming connections and whether the network allows the devices to communicate with each other.
- **Video missing in some apps.** Content providers may restrict screen mirroring.

[Report a problem](https://github.com/xnpty/mirrorgiacay/issues/new?template=bug_report.yml) · [Send feedback](https://github.com/xnpty/mirrorgiacay/issues/new?template=feedback.yml)

## Tests and licenses

After building and installing from source, run these commands from the project directory to test rendering, gestures, rotation and connection recovery with simulated data.

```sh
~/Applications/mirrorgiacay.app/Contents/MacOS/mirrorgiacay --diagnostics
./tools/test-native-ui.sh
```

See [copyright](COPYRIGHT), the [GPL-3.0 license](LICENSE), the [MIT notice](LICENSES/MIT.txt) and [component sources](LICENSES/NOTICE.md).
