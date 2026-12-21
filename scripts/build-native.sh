#!/bin/zsh
# Build and sign a universal macOS application. Installation is opt-in.
set -euo pipefail
cd "$(dirname "$0")/.."
product="MirrorGiaCay"
bundle="local.mirrorgiacay.app"
derived="${MIRRORGIACAY_DERIVED_DATA:-$PWD/build/NativeDerivedData.noindex}"
app="$derived/Build/Products/Release/$product.app"
install_dir="$HOME/Applications"
target="$install_dir/$product.app"
mode="${1:-build}"
[[ "$mode" == build || "$mode" == --install ]] || { echo "Usage: scripts/build-native.sh [--install]"; exit 2; }

receiver="$PWD/build/Receiver.noindex"
products="$receiver/Products"
for source in Receiver/*.swift Receiver/*.patch Receiver/*.mm Receiver/*.h scripts/build-{receiver,h264}.sh; do
    if [[ ! -f "$products/libAirPlayLink.dylib" || "$source" -nt "$products/libAirPlayLink.dylib" ]]; then
        ./scripts/build-receiver.sh
        break
    fi
done
xcodebuild -project mirrorgiacay.xcodeproj -scheme mirrorgiacay -configuration Release \
    -derivedDataPath "$derived" -destination 'generic/platform=macOS' -quiet \
    PRODUCT_NAME="$product" PRODUCT_BUNDLE_IDENTIFIER="$bundle" \
    INFOPLIST_KEY_CFBundleDisplayName="$product" \
    SWIFT_INCLUDE_PATHS="$products" LIBRARY_SEARCH_PATHS="$products" OTHER_LDFLAGS="-lAirPlayLink" \
    ARCHS="x86_64 arm64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
    SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule build

sign_bundle() {
    /usr/bin/codesign --force --options runtime --timestamp=none --sign - \
        --entitlements mirrorgiacay/mirrorgiacay.entitlements "$1"
    /usr/bin/codesign --verify --strict --all-architectures --verbose=1 "$1"
    /usr/bin/lipo "$1/Contents/MacOS/$product" -verify_arch x86_64 arm64
}

mkdir -p "$app/Contents/Frameworks" "$app/Contents/Resources/Licenses/Receiver"
cp "$products"/{libAirPlayLink,libcrypto.3}.dylib "$app/Contents/Frameworks/"
cp "$receiver/Source"/COPYING "$app/Contents/Resources/Licenses/Receiver/"
cp -R "$receiver/Source"/ThirdParty "$app/Contents/Resources/Licenses/Receiver/"
cp "$receiver/CPU/FFmpeg-LGPL-2.1.txt" "$app/Contents/Resources/Licenses/"
cp LICENSE "$app/Contents/Resources/Licenses/GPL-3.0.txt"
cp COPYRIGHT LICENSES/*.txt LICENSES/NOTICE.md "$app/Contents/Resources/Licenses/"
otool -L "$app/Contents/MacOS/$product" | grep -q '@rpath/libAirPlayLink.dylib'
sign_bundle "$app"
echo "Built: $app"
if [[ "$mode" == --install ]]; then
    mkdir -p "$install_dir"
    if [[ -e "$target" || -L "$target" ]]; then
        [[ ! -L "$target" && "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$target/Contents/Info.plist")" == "$bundle" ]] \
            || { echo "Refusing to replace an unrelated app at $target"; exit 1; }
    fi
    stage="$(mktemp -d "$install_dir/.mirrorgiacay.XXXXXXXX")"
    trap 'rm -rf "$stage"' EXIT
    local_app="$stage/$product.app"
    /usr/bin/ditto "$app" "$local_app"
    "$local_app/Contents/MacOS/$product" --diagnostics
    if [[ -e "$target" ]]; then
        mkdir -p "$PWD/build/Previous.noindex"
        previous="$PWD/build/Previous.noindex/previous-$(date '+%Y%m%d-%H%M%S')-$product.app.backup"
        [[ ! -e "$previous" ]] || exit 1
        /bin/mv "$target" "$previous"
        echo "Previous personal build: $previous"
    fi
    if ! /bin/mv "$local_app" "$target"; then
        [[ -z "${previous:-}" ]] || /bin/mv "$previous" "$target"
        exit 1
    fi
    echo "Installed: $target"
fi
