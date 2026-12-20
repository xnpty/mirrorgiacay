#!/bin/zsh
# Build only the H.264 software decoder and its internal SIMD routines.
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$PWD/build/Receiver.noindex"
version=6.1.6
src="$dir/ffmpeg-$version"
target="$dir/CPU"
mkdir -p "$target"
if [[ -f "$target/lib/libavcodec.a" && -f "$target/lib/libavutil.a" && "$target/lib/libavcodec.a" -nt "$0" ]]; then exit 0; fi
archive="$dir/ffmpeg-$version.tar.xz"
cache="/opt/local/var/macports/distfiles/ffmpeg/ffmpeg-$version.tar.xz"
if [[ ! -f "$archive" ]]; then
    if [[ -f "$cache" ]]; then cp "$cache" "$archive"; else
        curl --fail --location --retry 2 --output "$archive.part" "https://ffmpeg.org/releases/ffmpeg-$version.tar.xz"
        mv "$archive.part" "$archive"
    fi
fi
echo "d4fcb164028dd3beee5d92c0ac72e46aac6973c75ea12dc14de07bf8f407370a  $archive" | shasum -a 256 -c
if [[ ! -x "$src/configure" ]]; then tar -xf "$archive" -C "$dir"; fi
mkdir -p "$dir/ffmpeg-intel"
cd "$dir/ffmpeg-intel"
"$src/configure" --prefix="$target" --target-os=darwin --arch=x86_64 --enable-cross-compile \
    --cc=clang --cxx=clang++ --extra-cflags="-arch x86_64 -mmacosx-version-min=13.0" \
    --extra-ldflags="-arch x86_64 -mmacosx-version-min=13.0" --enable-pic \
    --disable-autodetect --disable-all --disable-programs --disable-doc --disable-debug \
    --disable-network --disable-shared --enable-static --enable-avcodec --enable-avutil \
    --enable-pthreads --enable-decoder=h264 --enable-parser=h264
make -j5 install-libs install-headers
cp "$src/COPYING.LGPLv2.1" "$target/FFmpeg-LGPL-2.1.txt"
echo "Built FFmpeg H.264 decoder."
