#!/bin/zsh
# Standalone offline checks, including headless AppKit windows and synthetic NV12 frames.
set -euo pipefail
setopt extendedglob
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
opts=(-swift-version 5 -target "$(uname -m)-apple-macos13.0" -whole-module-optimization -num-threads 4)
air=()
lib="$PWD/build/Receiver.noindex/Products"
if [[ -f "$lib/libAirPlayLink.dylib" ]]; then
    air=(-I "$lib" -L "$lib" -lAirPlayLink -Xlinker -rpath -Xlinker "$lib")
    if [[ "$(uname -m)" == x86_64 && -f "$lib/CPUDecoder.h" ]]; then
        encoder="$(command -v ffmpeg8 || command -v ffmpeg || true)"
        if [[ -n "$encoder" ]]; then
            for size in 880x1920 1920x880; do
                "$encoder" -loglevel error -f lavfi -i "testsrc2=s=${size}:r=60" -frames:v 80 \
                    -pix_fmt yuv420p -c:v libx264 -threads 3 -preset veryfast -tune zerolatency \
                    -x264-params "keyint=30:aud=1:slices=3:repeat-headers=1" -f h264 "$dir/$size.h264"
            done
            swiftc $opts $air -O -parse-as-library tools/CPUDecoderTests.swift mirrorgiacay/DisplayColor.swift -o "$dir/cpu"
            "$dir/cpu" "$dir/880x1920.h264" "$dir/1920x880.h264" "$dir/880x1920.h264"
            swiftc $opts $air -O -parse-as-library tools/ReceiverContinuityTests.swift mirrorgiacay/DisplayColor.swift \
                Receiver/IntelVideo.swift build/Receiver.noindex/Source/Video/*.swift -o "$dir/continuity"
            "$dir/continuity" "$dir/880x1920.h264" "$dir/1920x880.h264"
        fi
    fi
fi
swiftc $opts -parse-as-library tools/ReceiverRecordsTests.swift Receiver/LANDiscovery.swift -o "$dir/discovery"
"$dir/discovery"
swiftc $opts -O -parse-as-library tools/VideoDetailTests.swift mirrorgiacay/{VideoDetail,DisplayColor}.swift -o "$dir/detail"
"$dir/detail"
swiftc $opts $air -D MIRRORGIACAY_UI_TESTS -parse-as-library tools/MirrorUITests.swift \
    mirrorgiacay/*.swift mirrorgiacay/{Control,Native,Wireless}/*.swift -o "$dir/ui"
"$dir/ui"
swiftc $opts -O tools/nativetouch/main.swift mirrorgiacay/{Native,Control}/*.swift \
    mirrorgiacay/Wireless/{Heartbeat,WiFiFinder}.swift -o "$dir/native"
"$dir/native" selftest
