#!/bin/zsh
# Copyright © 2026 xnpty
# Build the runtime library in the project. Never install it into a system path.
set -euo pipefail
cd "${0:A:h:h}"
base="$PWD/build/Receiver.noindex"
version=3.6.3
sha256=243a86649cf6f23eeb6a2ff2456e09e5d77dd9018a54d3d96b0c6bdd6ba6c7f1
archive="$base/openssl-$version.tar.gz"
runtime="$base/Runtime"
mkdir -p "$runtime"
if [[ ! -f "$archive" ]]; then
    curl -fsSL --retry 3 -o "$archive.part" "https://github.com/openssl/openssl/releases/download/openssl-$version/openssl-$version.tar.gz"
    echo "$sha256  $archive.part" | shasum -a 256 -c
    mv "$archive.part" "$archive"
fi
echo "$sha256  $archive" | shasum -a 256 -c
export CC="$(xcrun --sdk macosx --find clang)"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export MACOSX_DEPLOYMENT_TARGET=13.0
jobs="$(sysctl -n hw.logicalcpu)"
if (( jobs > 8 )); then jobs=8; fi
for cpu in x86_64 arm64; do
    src="$runtime/$cpu"
    if [[ -f "$src/.$version" && -f "$src/libcrypto.3.dylib" && "$src/libcrypto.3.dylib" -nt "$0" ]]; then
        continue
    fi
    mkdir -p "$src"
    tar -xzf "$archive" -C "$src" --strip-components=1
    (
        cd "$src"
        ./Configure "darwin64-$cpu-cc" shared no-tests no-apps no-docs \
            --prefix=/usr/local/mirrorgiacay --openssldir=/etc/ssl
        make -j"$jobs" build_generated
        make -j"$jobs" libcrypto.3.dylib
        lipo libcrypto.3.dylib -verify_arch "$cpu"
        touch ".$version"
    )
done
lipo -create "$runtime"/{x86_64,arm64}/libcrypto.3.dylib -output "$runtime/libcrypto.3.dylib"
lipo "$runtime/libcrypto.3.dylib" -verify_arch x86_64 arm64
echo "Built universal runtime library."
