**Copyright © 2026 xnpty**

# Building mirrorgiacay 1.0.0

Start with the [build prerequisites](README.md#build-from-source). The source kit on the release page includes the three versioned dependency archives in `build/Receiver.noindex/`. The scripts verify their checksums. A clean checkout downloads the same archives on demand.

```sh
./scripts/build-release-library.sh
export MIRRORGIACAY_OPENSSL_HEADERS="$PWD/build/Receiver.noindex/Runtime/x86_64/include"
export MIRRORGIACAY_LIBCRYPTO="$PWD/build/Receiver.noindex/Runtime/libcrypto.3.dylib"
./scripts/build-receiver.sh
./scripts/build-native.sh
./tools/test-native-ui.sh
```

To produce your own disk image, select your own code signing identity by its fingerprint. This embeds your certificate, including any name and email on it, in the signed files. Keep private keys in the local keychain. Packaging and notarization are separate steps.

```sh
/usr/bin/python3 -m venv build/packaging
build/packaging/bin/python -m pip install dmgbuild==1.6.5 ds-store==1.3.1 mac-alias==2.2.2
export DMGBUILD="$PWD/build/packaging/bin/dmgbuild"
security find-identity -v -p codesigning
SIGN_IDENTITY="<your signing identity fingerprint>" ./scripts/make-dmg.sh
shasum -a 256 build/Release/mirrorgiacay-1.0.0.dmg
```

The packaging script stages a copy, strips local symbols, signs nested libraries first, and verifies the installed layout on a read-only mount. Set `SIGN_TIMESTAMP=1` to request a secure timestamp for a distribution signature.
