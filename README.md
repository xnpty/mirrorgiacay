<p align="center"><strong>Copyright © 2026 xnpty</strong></p>

<p align="center">
  <img src="mirrorgiacay/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" alt="" width="104">
</p>

<h1 align="center">MirrorGiaCay</h1>

<p align="center"><strong>English</strong> · <a href="README.vi.md">Tiếng Việt</a></p>

<p align="center">
  Mirror and control your iPhone from your Mac over Wi-Fi or USB.<br>
  <b>macOS 13+</b> · Intel <code>x86_64</code> · Apple silicon <code>arm64</code>
</p>

<p align="center">
  <strong><a href="https://github.com/xnpty/mirrorgiacay/releases/download/v3.7/MirrorGiaCay-3.7.dmg">Download MirrorGiaCay 3.7 (25) for Mac</a></strong>
  · <a href="https://github.com/xnpty/mirrorgiacay/releases/tag/v3.7">Release notes</a>
</p>

## About

- **Watch and listen on your Mac.** AirPlay carries H.264 video and audio over Wi-Fi. On Intel, the CPU decodes video. Playback targets 60 fps at up to 1920 pixels on the long edge. The iPhone, network and Mac determine the actual rate.
- **Click, swipe and type.** Click to tap, drag to swipe, or hold for a long press. Type with your Mac keyboard or compose text with accents and emoji.
- **Rotate with your iPhone.** The window turns between portrait and landscape. Move the pointer to the top edge to reveal the controls outside the picture.
- **Choose the sharpness.** Adjust the picture under **View → Sharpness**. If a frame is damaged, the last complete frame stays visible until playback resumes.

## Install from the DMG

1. Download **MirrorGiaCay-3.7.dmg** from the link above and open it.
2. Quit any running copy of **MirrorGiaCay**. Drag the new app into **Applications** and choose **Replace** if prompted.
3. Close the installer window, eject the disk image and open **MirrorGiaCay** from Applications.

Version 3.7 (25) is signed with an Apple Development certificate and has not been notarized by Apple. macOS may show a warning or block the app. You can compare the file’s SHA-256 checksum with the release notes before installing.

**MirrorGiaCay → About MirrorGiaCay** opens in English by default. Select **Tiếng Việt** there to see the Vietnamese description and open the Vietnamese guide. The window remembers your choice.

## Build from source

Install the full macOS development tools with `xcodebuild` and `swiftc`, plus `nasm`. The first build downloads the required libraries.

```sh
git clone https://github.com/xnpty/mirrorgiacay.git
cd mirrorgiacay
./scripts/build-native.sh --install
open ~/Applications/MirrorGiaCay.app
```

Source builds use a local signature. If an app with the same bundle identifier is already installed in this location, the script backs it up under `build/Previous.noindex/`. Run `./scripts/build-native.sh` to build without installing.

## Connect

### Wi-Fi

1. Unlock your iPhone and connect both devices to the same Wi-Fi network.
2. Select **Start AirPlay** or press **⌘5** on the Mac. Allow local network access when prompted.
3. On your iPhone, open **Control Center → Screen Mirroring**. Select the **MirrorGiaCay-…** name shown on your Mac. If prompted, enter the code from the Mac on your iPhone.

### Wireless control

**First time on this Mac? Connect each new iPhone by USB once to set up wireless control.** AirPlay by itself carries video and sound. You can skip USB if you only want to watch and listen.

1. Connect only the iPhone you want to control, unlock it and tap **Trust** if asked. Confirm on the Mac too.
2. In MirrorGiaCay, choose **Device → Connect over Wi-Fi**. If you are already mirroring, press **⌘K** to open the control panel. Click **Turn On Wi-Fi** if prompted. You can also enable **Show this iPhone when on Wi-Fi** in the phone’s sync settings on the Mac and click **Apply**.
3. Keep your iPhone unlocked and connected. If MirrorGiaCay sends developer tools, wait for the iPhone to confirm setup after the transfer reaches 100%. Try scrolling from the Mac before you unplug the cable.

**Next time**, unlock the paired iPhone and connect it to the same Wi-Fi network as this Mac. You can control it without plugging it in. Repeat the setup for each new iPhone or Mac.

Built-in control requires iOS 17 or later and **Settings → Privacy & Security → Developer Mode** on iPhone. Restart and confirm if prompted. If this Mac also offers **Pair Wirelessly** for iOS 27 or later, you can choose **+ → Pair Nearby Device** there and confirm on the iPhone.

The Mac may need internet access to prepare the developer tools for each iPhone. Keep watching while setup runs, or select **View Only**. Control automatically reconnects to the paired phone that is sending the picture.

### USB

Select **Not Now → Connect with USB**, plug in the cable and unlock your iPhone. macOS may request camera permission for the picture and microphone permission for audio.

If USB video arrives with damaged color data, MirrorGiaCay keeps the last good frame. After repeated bad or missing frames, it reopens the video output while keeping the audio and control connections in place. If the picture stays frozen, press **⌘R** to reconnect.

## Shortcuts

| Keys | Action |
| --- | --- |
| ⌘1 / ⌘2 | Home Screen / App Switcher |
| ⌘3 / ⌘4 | Search / Control Center |
| ⌘5 / ⌥⌘5 | Open / stop the AirPlay receiver |
| ⌘K | View setup while connecting, or toggle control once connected |
| ⌘V | Paste text or copy it to the iPhone clipboard |
| ⌘T | Open the optional text editor on iOS below 27 |
| ⌘R | Reconnect |
| ⌘S | Save a screenshot to the desktop |

Click an iPhone text field and start typing when direct input is supported. Typing never opens an extra window. On iOS 27 and later the editor is hidden. On earlier versions with clipboard-only input, **⌘T** opens it manually and **⌘Return** copies your draft. You can also copy text on the Mac and press **⌘V** in the phone window. If direct input is unavailable, long-press the field and choose **Paste**. Transferring text this way replaces the contents of the iPhone clipboard.

## Troubleshooting

- **A second iPhone shows video but ignores clicks.** Each iPhone needs its own [wireless control setup](#wireless-control). Connect that phone by USB, open **⌘K** while mirroring and click **Turn On Wi-Fi** if prompted. See [Wi-Fi setup on Mac](https://support.apple.com/102471).
- **A video reports a playback error.** Start [Screen Mirroring from Control Center](https://support.apple.com/102661) before starting the video. MirrorGiaCay receives the iPhone screen and sound. The AirPlay button inside a video player may request direct video playback, which MirrorGiaCay does not support.
- **Music and video pause together.** If the router is nearby, try connecting both devices to the same 5 GHz Wi-Fi network. MirrorGiaCay buffers audio separately to absorb brief delays. A longer interruption can still pause playback.
- **Small text looks soft.** Try **View → Match Display Pixels**, then choose **View → Sharpness → Extra Sharp** if you want stronger edges.
- **Slow picture or no sound on Wi-Fi.** Press **⌘5** and check that your iPhone has selected the matching receiver name. Compatibility mode uses still images and carries no audio.
- **Disconnected.** The receiver stays available for three minutes after the iPhone ends a session. Select it again on your iPhone. After three minutes, press **⌘5** to start the receiver again.
- **Receiver missing.** Check local network permission, incoming connections and whether the network allows the devices to communicate with each other.
- **Video missing in some apps.** Content providers may restrict screen mirroring.

[Report a problem](https://github.com/xnpty/mirrorgiacay/issues/new?template=bug_report.yml) · [Send feedback](https://github.com/xnpty/mirrorgiacay/issues/new?template=feedback.yml)

## Tests and licenses

After building and installing from source, run these commands from the project directory to test rendering, gestures, rotation and connection recovery with simulated data.

```sh
~/Applications/MirrorGiaCay.app/Contents/MacOS/MirrorGiaCay --diagnostics
./tools/test-native-ui.sh
```

See [copyright](COPYRIGHT), the [GPL-3.0 license](LICENSE), the [MIT notice](LICENSES/MIT.txt) and [component sources](LICENSES/NOTICE.md).
