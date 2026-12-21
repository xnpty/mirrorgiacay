**Copyright © 2026 xnpty**

# Building MirrorGiaCay 3.7 (25)

Start with the [build prerequisites](README.md#build-from-source). The source kit on the release page includes the three versioned dependency archives in `build/Receiver.noindex/`. The scripts verify their checksums. A clean checkout downloads the same archives on demand.

```sh
./scripts/build-release-library.sh
export MIRRORGIACAY_OPENSSL_HEADERS="$PWD/build/Receiver.noindex/Runtime/x86_64/include"
export MIRRORGIACAY_LIBCRYPTO="$PWD/build/Receiver.noindex/Runtime/libcrypto.3.dylib"
./scripts/build-receiver.sh
./scripts/build-native.sh
./tools/test-native-ui.sh
```

The tests run in-memory requests through the receiver, including repeated setup, a change in audio format, an audio-only pause and unsupported direct video requests. The control tests simulate the five-file developer tools transfer, stalled connections, early rejections and cancellations. USB tests check video recovery with damaged color data and dropped frames. The offline player renders PCM, AAC-LC and AAC-ELD at 44.1 and 48 kHz. On Intel, run `MIRRORGIACAY_BENCHMARK=1 ./tools/test-native-ui.sh` with an FFmpeg encoder that includes libx264. This times CPU decoding, sharpening and rendering of 600 synthetic frames per orientation at a simulated 60 Hz. Wi-Fi and iPhone capture are outside the test.

Before publishing, use a paired iPhone on the same Wi-Fi. Start Screen Mirroring in Control Center, play an ordinary video, seek, pause, resume and switch videos. Repeat after typing a search from the Mac. Confirm the picture, Mac audio and controls survive each transition. Test a new phone with the one-time USB steps in the [wireless control guide](README.md#wireless-control).

The default build directory is `build/NativeDerivedData.noindex` to keep test copies out of Spotlight. If a local build is running, set `export MIRRORGIACAY_DERIVED_DATA="$PWD/build/Distribution.noindex/3.7-25"` before both the native build and packaging steps to use a separate output directory.

To produce your own disk image, select your own code signing identity by its fingerprint. This embeds your certificate, including any name and email on it, in the signed files. Keep private keys in the local keychain. Packaging and notarization are separate steps.

```sh
/usr/bin/python3 -m venv build/packaging
build/packaging/bin/python -m pip install dmgbuild==1.6.5 ds-store==1.3.1 mac-alias==2.2.2
export DMGBUILD="$PWD/build/packaging/bin/dmgbuild"
security find-identity -v -p codesigning
SIGN_IDENTITY="<your signing identity fingerprint>" ./scripts/make-dmg.sh
shasum -a 256 build/Release/MirrorGiaCay-3.7.dmg
```

Set `MIRRORGIACAY_RELEASE_DIR` to keep separate builds in their own output folders. The packaging script stages a copy, strips local symbols, signs nested libraries first, and verifies the installed layout on a read-only mount. Set `SIGN_TIMESTAMP=1` to request a secure timestamp for a distribution signature.
