#!/bin/zsh
# Standalone offline checks, including headless AppKit windows and synthetic NV12 frames.
set -euo pipefail
setopt extendedglob
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
opts=(-swift-version 5 -target "$(uname -m)-apple-macos13.0" -whole-module-optimization -num-threads 4)
air=()
benchmark="${MIRRORGIACAY_BENCHMARK:-0}"
lib="$PWD/build/Receiver.noindex/Products"
if [[ -f "$lib/libAirPlayLink.dylib" ]]; then
    air=(-I "$lib" -L "$lib" -lAirPlayLink -Xlinker -rpath -Xlinker "$lib")
    clang -O2 -I"$lib" -I"$lib/../Source/AirPlay" -Wl,-dead_strip tools/AudioReorderTests.c -o "$dir/reorder"
    "$dir/reorder"
    clang -O2 -Wno-format -Wno-deprecated-declarations -I"$lib" -I"$lib/../Source/AirPlay" \
        -I"$lib/../Source/AirPlay/plist" -L"$lib" -lAirPlayLink -Wl,-rpath,"$lib" -Wl,-dead_strip \
        tools/PlaybackSessionTests.c -o "$dir/playback"
    "$dir/playback"
    swiftc $opts -O -D MIRRORGIACAY_AUDIO_TESTS -parse-as-library tools/AudioContinuityTests.swift \
        Receiver/AudioContinuity.swift "$lib"/{AirPlayAudioFormat,AudioPacketDecoder,AudioPlaybackEngine}.swift -o "$dir/audio"
    "$dir/audio"
    if [[ "$(uname -m)" == x86_64 && -f "$lib/CPUDecoder.h" ]]; then
        encoder="$(command -v ffmpeg8 || command -v ffmpeg || true)"
        if [[ -n "$encoder" ]]; then
            frames=80
            if [[ "$benchmark" == 1 ]]; then frames=600; fi
            for size in 880x1920 1920x880; do
                "$encoder" -loglevel error -f lavfi -i "testsrc2=s=${size}:r=60" -frames:v "$frames" \
                    -pix_fmt yuv420p -c:v libx264 -threads 3 -preset veryfast -tune zerolatency \
                    -x264-params "keyint=30:aud=1:slices=3:repeat-headers=1" -f h264 "$dir/$size.h264"
            done
            swiftc $opts $air -O -parse-as-library tools/CPUDecoderTests.swift mirrorgiacay/DisplayColor.swift -o "$dir/cpu"
            "$dir/cpu" "$dir/880x1920.h264" "$dir/1920x880.h264" "$dir/880x1920.h264"
            swiftc $opts $air -O -parse-as-library tools/ReceiverContinuityTests.swift mirrorgiacay/DisplayColor.swift \
                Receiver/IntelVideo.swift "$lib"/Video/*.swift -o "$dir/continuity"
            "$dir/continuity" "$dir/880x1920.h264" "$dir/1920x880.h264"
            if [[ "$benchmark" == 1 ]]; then
                swiftc $opts $air -O -D MIRRORGIACAY_UI_TESTS -parse-as-library tools/PresentationTests.swift \
                    mirrorgiacay/*.swift mirrorgiacay/{Control,Native,Wireless}/*.swift -o "$dir/presentation"
                "$dir/presentation" "$dir/880x1920.h264" "$dir/1920x880.h264"
            fi
        fi
    fi
fi
if [[ "$benchmark" == 1 && ! -x "$dir/presentation" ]]; then
    echo "Timing requires an Intel Mac, the built receiver, and ffmpeg with libx264." >&2
    exit 1
fi
swiftc $opts -parse-as-library tools/ReceiverRecordsTests.swift Receiver/LANDiscovery.swift -o "$dir/discovery"
"$dir/discovery"
swiftc $opts -O -parse-as-library tools/VideoDetailTests.swift mirrorgiacay/{VideoDetail,DisplayColor}.swift -o "$dir/detail"
"$dir/detail"
swiftc $opts $air -D MIRRORGIACAY_UI_TESTS -parse-as-library tools/MirrorUITests.swift \
    mirrorgiacay/*.swift mirrorgiacay/{Control,Native,Wireless}/*.swift -o "$dir/ui"
"$dir/ui"
swiftc $opts -O -parse-as-library tools/ControlTransferTests.swift mirrorgiacay/{Native,Control}/*.swift \
    mirrorgiacay/Wireless/{Heartbeat,WiFiFinder}.swift -o "$dir/transfer"
"$dir/transfer"
swiftc $opts -O tools/nativetouch/main.swift mirrorgiacay/{Native,Control}/*.swift \
    mirrorgiacay/Wireless/{Heartbeat,WiFiFinder}.swift -o "$dir/native"
"$dir/native" selftest
