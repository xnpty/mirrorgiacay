#!/bin/zsh
# Build the two receiver slices from a pinned source archive.
set -euo pipefail
cd "$(dirname "$0")/.."
base="$PWD/build/Receiver.noindex"
dep="$base/Source"
pin=e17abf58a18a1c58daefabedc025aedeb4e0ee1f
digest=1cece09f08aa20583387db0b3335f274c39dbe756a2ce8d5336eb45b8b7231f0
archive="$base/receiver-$pin.tar.gz"
out="$base/Products"
mkdir -p "$base" "$out" "$out/AirPlayLink.swiftmodule"
if [[ ! -f "$archive" ]]; then
    curl -fLsS --retry 3 --output "$archive.part" "https://api.github.com/repositories/1403346765/tarball/$pin"
    echo "$digest  $archive.part" | shasum -a 256 -c
    mv "$archive.part" "$archive"
fi
echo "$digest  $archive" | shasum -a 256 -c
if [[ ! -f "$dep/.$pin" || ! -f "$dep/Bridge/AirPlayReceiverBridge.h" ]]; then
    temp="$(mktemp -d "$base/new-source.XXXXXXXX")"
    tar -xzf "$archive" --strip-components=1 -C "$temp"
    test -f "$temp/Bridge/AirPlayReceiverBridge.h"
    touch "$temp/.$pin"
    if [[ -e "$dep" ]]; then mv "$dep" "$temp.previous"; fi
    mv "$temp" "$dep"
fi
headers="${MIRRORGIACAY_OPENSSL_HEADERS:-}"
library="${MIRRORGIACAY_LIBCRYPTO:-}"
for prefix in /opt/local/libexec/openssl3 /opt/homebrew/opt/openssl@3 /usr/local/opt/openssl@3 /opt/local; do
    if [[ -z "$headers" && -f "$prefix/include/openssl/evp.h" ]]; then headers="$prefix/include"; fi
    if [[ -z "$library" && -f "$prefix/lib/libcrypto.3.dylib" ]] && lipo "$prefix/lib/libcrypto.3.dylib" -verify_arch x86_64 arm64 >/dev/null 2>&1; then
        library="$prefix/lib/libcrypto.3.dylib"
    fi
done
if [[ -z "$library" ]]; then
    for file in /Library/Frameworks/Python.framework/Versions/3.*/lib/libcrypto.3.dylib(NOn); do
        if lipo "$file" -verify_arch x86_64 arm64 >/dev/null 2>&1; then library="$file"; break; fi
    done
fi
if [[ ! -f "$headers/openssl/evp.h" || ! -f "$library" ]]; then
    # The pinned dependency checks the source digest before compiling each slice.
    intel="$(zsh "$dep/Scripts/prepare-openssl.sh" 13.0 x86_64)"
    arm="$(zsh "$dep/Scripts/prepare-openssl.sh" 13.0 arm64)"
    headers="$intel/include"
    library="$base/libcrypto.3.dylib"
    lipo -create "$intel/lib/libcrypto.3.dylib" "$arm/lib/libcrypto.3.dylib" -output "$library"
fi
lipo "$library" -verify_arch x86_64 arm64
./scripts/build-h264.sh
cpu_codec="$base/CPU"
cp -f Receiver/CPUDecoder.h "$out/"
cp -f "$library" "$out/libcrypto.3.dylib"
chmod 644 "$out/libcrypto.3.dylib"
install_name_tool -id '@rpath/libcrypto.3.dylib' "$out/libcrypto.3.dylib"
codesign --force --timestamp=none -s - "$out/libcrypto.3.dylib"
cp -f "$dep/Bridge/"AirPlayReceiverBridge.{h,mm} "$dep/AirPlay/dnssd.c" "$dep/Services/AirPlayReceiverService.swift" "$out/"
# Apply the pinned local-network adapter only to the generated build copies.
patch -s -d "$out" -p1 < "$PWD/Receiver/ServiceRecords.patch"
cp -f "$dep/AirPlay"/{httpd,raop,raop_buffer,raop_rtp,raop_rtp_mirror,raop_ntp}.c "$out/"
patch -s -d "$out" -p1 < "$PWD/Receiver/Shutdown.patch"
cp -f "$dep"/Audio/*.swift "$out/"
patch -s -d "$out" -p1 < "$PWD/Receiver/AudioOutput.patch"
sed -i '' '/private let queue = DispatchQueue/s/label: "[^"]*"/label: "local.mirrorgiacay.audio"/' "$out/AudioPlaybackEngine.swift"
patch -s -d "$out" -p1 < "$PWD/Receiver/Sender.patch"
patch -s -d "$out" -p1 < "$PWD/Receiver/AudioTransport.patch"
cp -f "$dep/AirPlay"/{dnssdint,raop_handlers}.h "$out/"
patch -s -d "$out" -p1 < "$PWD/Receiver/Playback.patch"
mkdir -p "$out/Video"
cp -f "$dep"/Video/*.swift "$out/Video/"
patch -s -d "$out/Video" -p1 < "$PWD/Receiver/CompleteFrames.patch"

# Use a square ceiling so a portrait phone has the same long-side budget
# as landscape. The sender chooses the actual picture size and aspect ratio.
sed -i '' -e 's/raop_set_plist(_raop, "height", 1080);/raop_set_plist(_raop, "height", 1920);/' \
    -e 's/raop_set_log_level(_raop, LOGGER_DEBUG);/raop_set_log_level(_raop, LOGGER_ERR);/' \
    -e '/NSURL \*appSupportURL = /s/@"[^"]*" isDirectory:YES/@"mirrorgiacay" isDirectory:YES/' \
    -e 's/Bonjour\/AWDL service registration failed/Bonjour service registration failed/' \
    -e 's/NSLog(@"\[AirPlay\] %@", message);/if (level <= LOGGER_ERR) NSLog(@"[AirPlay] receiver error");/' \
    -e '/\[self _logMessage:@"Stopping AirPlay receiver/a\
    if (_raop) raop_stop(_raop);
' \
    -e '/PIN requested:/d' -e '/Registered trusted client:/d' \
    "$out/AirPlayReceiverBridge.mm"
grep -q 'raop_set_plist(_raop, "height", 1920);' "$out/AirPlayReceiverBridge.mm"
grep -q '@"mirrorgiacay" isDirectory:YES' "$out/AirPlayReceiverBridge.mm"
[[ "$(grep -c '0, kDNSServiceInterfaceIndexAny,' "$out/dnssd.c")" == 2 ]]
printf '%s\n' 'module ReceiverBridge { header "AirPlayReceiverBridge.h" header "CPUDecoder.h" export * }' > "$out/module.modulemap"
sed -i '' '1i\
import ReceiverBridge
' "$out/AirPlayReceiverService.swift"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
for cpu in x86_64 arm64; do
    obj="$base/$cpu"
    mkdir -p "$obj"
    common=(-arch "$cpu" -isysroot "$sdk" -mmacosx-version-min=13.0 -O2 -I"$dep/AirPlay" -I"$dep/AirPlay/plist" -I"$headers")
    objects=()
    for src in "$dep"/AirPlay/**/*.c; do
        relative="${src#$dep/AirPlay/}"
        object="$obj/${relative//\//_}.o"
        case "$relative" in
            dnssd.c|httpd.c|raop.c|raop_buffer.c|raop_rtp.c|raop_rtp_mirror.c|raop_ntp.c) src="$out/$relative" ;;
        esac
        if [[ ! -f "$object" || "$src" -nt "$object" || "$0" -nt "$object" || "$library" -nt "$object" ]]; then
            clang $common -DOPENSSL_API_COMPAT=0x10101000L -fno-strict-aliasing -Wno-deprecated-declarations \
                -Wno-format -c "$src" -o "$object"
        fi
        objects+=("$object")
    done
    clang++ $common -fobjc-arc -fobjc-weak -c "$out/AirPlayReceiverBridge.mm" -o "$obj/bridge.o"
    if [[ "${1:-}" == --objects ]]; then continue; fi
    if [[ "$cpu" == x86_64 ]]; then
        clang++ $common -std=c++17 -O3 -I"$cpu_codec/include" -fobjc-arc -c Receiver/CPUDecoder.mm -o "$obj/cpu.o"
        objects+=("$obj/cpu.o" "$cpu_codec/lib/libavcodec.a" "$cpu_codec/lib/libavutil.a")
    fi
    swiftc -swift-version 5 -target "$cpu-apple-macos13.0" -sdk "$sdk" -I "$out" -O \
        -parse-as-library -whole-module-optimization -module-name AirPlayLink -emit-library -emit-module \
        -emit-module-path "$out/AirPlayLink.swiftmodule/$cpu-apple-macos.swiftmodule" \
        -Xlinker -install_name -Xlinker '@rpath/libAirPlayLink.dylib' -Xlinker -rpath -Xlinker '@loader_path' \
        "$out/AirPlayReceiverService.swift" "$dep"/Domain/*.swift "$out"/{AirPlayAudioFormat,AudioPacketDecoder,AudioPlaybackEngine}.swift "$out"/Video/*.swift \
        Receiver/*.swift "$obj/bridge.o" $objects "$out/libcrypto.3.dylib" \
        -lc++ -framework AppKit -framework IOKit -framework SystemConfiguration -o "$obj/libAirPlayLink.dylib"
done
if [[ "${1:-}" == --objects ]]; then exit 0; fi
lipo -create "$base"/{x86_64,arm64}/libAirPlayLink.dylib -output "$out/libAirPlayLink.dylib"
codesign --force --timestamp=none -s - "$out/libAirPlayLink.dylib"
lipo "$out/libAirPlayLink.dylib" -verify_arch x86_64 arm64
echo "Built AirPlay receiver for x86_64 + arm64."
