#!/bin/zsh
# Copyright © 2026 xnpty
# Supply the fingerprint of a local signing identity. Never export a private key.
set -euo pipefail
cd "${0:A:h:h}"
: "${SIGN_IDENTITY:?Set SIGN_IDENTITY to the fingerprint of a local code signing identity}"
[[ "$SIGN_IDENTITY" != "-" && "${#SIGN_IDENTITY}" == 40 ]] || exit 2
dmgbuild="${DMGBUILD:-dmgbuild}"
out="${MIRRORGIACAY_RELEASE_DIR:-$PWD/build/Release}"
mkdir -p "$out"
derived="${MIRRORGIACAY_DERIVED_DATA:-$PWD/build/NativeDerivedData.noindex}"
src="$derived/Build/Products/Release/MirrorGiaCay.app"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$src/Contents/Info.plist")"
stage="$(mktemp -d "$out/staging.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/MirrorGiaCay.app"
dmg="$stage/MirrorGiaCay-$version.dmg"
ditto "$src" "$app"
# Drop the linker's local file paths before replacing the build signature.
xcrun strip -S -x "$app/Contents/MacOS/MirrorGiaCay"
stamp=(--timestamp=none)
if [[ "${SIGN_TIMESTAMP:-0}" == 1 ]]; then stamp=(--timestamp); fi
for code in "$app/Contents/Frameworks/libcrypto.3.dylib" "$app/Contents/Frameworks/libAirPlayLink.dylib" "$app"; do
    echo "Signing ${code:t}"
    args=()
    if [[ "$code" == "$app" ]]; then args=(--entitlements mirrorgiacay/mirrorgiacay.entitlements); fi
    codesign --force --options runtime $stamp --sign "$SIGN_IDENTITY" $args "$code"
    binary="$code"
    if [[ -d "$code" ]]; then binary="$app/Contents/MacOS/MirrorGiaCay"; fi
    lipo "$binary" -verify_arch arm64 x86_64
    codesign --verify --strict --all-architectures "$code"
done
codesign --verify --deep --strict --all-architectures "$app"
"$app/Contents/MacOS/MirrorGiaCay" --diagnostics
swift scripts/dmg-background.swift "$stage" "$version"
"$dmgbuild" -s scripts/dmg-layout.py -D "app=$app" -D "background=$stage/background.png" MirrorGiaCay "$dmg"
echo "Signing ${dmg:t}"
codesign --force $stamp --sign "$SIGN_IDENTITY" --identifier local.mirrorgiacay.dmg "$dmg"
codesign --verify --strict "$dmg"
hdiutil verify -quiet "$dmg"
(
    mount="$stage/volume"
    mkdir "$mount"
    hdiutil attach -quiet -nobrowse -noautoopen -readonly -mountpoint "$mount" "$dmg"
    trap 'hdiutil detach -quiet "$mount"' EXIT
    [[ "$(readlink "$mount/Applications")" == /Applications ]]
    codesign --verify --strict --deep --all-architectures "$mount/MirrorGiaCay.app"
    "$mount/MirrorGiaCay.app/Contents/MacOS/MirrorGiaCay" --diagnostics
)
mv "$dmg" "$out/"
echo "Verified $out/${dmg:t}"
