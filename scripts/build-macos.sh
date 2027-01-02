#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
case "${1:-}" in
    "") bash scripts/build-backend.sh
        swift build -c release --product Mowen
        binary="$(swift build -c release --show-bin-path)/Mowen" ;;
    --universal)
        export MOWEN_NATIVE_DIR="$PWD/.build/mowen-universal"
        mkdir -p "$MOWEN_NATIVE_DIR"
        libs=()
        bins=()
        for cpu in aarch64 x86_64; do
            triple="$cpu-apple-darwin"
            cargo build --release --locked --target "$triple" --manifest-path backend/Cargo.toml --target-dir backend/target
            libs+=("backend/target/$triple/release/libmowen_backend.a")
        done
        lipo -create "${libs[@]}" -output "$MOWEN_NATIVE_DIR/libmowen_backend.a"
        for cpu in arm64 x86_64; do
            args=(-c release --arch "$cpu" --scratch-path ".build/mac-$cpu")
            swift build "${args[@]}" --product Mowen
            bins+=("$(swift build "${args[@]}" --show-bin-path)/Mowen")
        done
        binary="$MOWEN_NATIVE_DIR/Mowen"
        lipo -create "${bins[@]}" -output "$binary"
        for cpu in arm64 x86_64; do
            lipo "$binary" -verify_arch "$cpu"
        done ;;
    *) echo "用法：bash scripts/build-macos.sh [--universal]" >&2; exit 2 ;;
esac
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/.build.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Mowen.app"
icons="$stage/Mowen.iconset"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources/Brand" "$resources/Pi" "$icons"
cp "$binary" "$app/Contents/MacOS/Mowen"
cp Resources/Info.plist "$app/Contents/"
bash scripts/bundle-notices.sh "$resources"
mkdir -p "$resources/Skills/mozi"
cp Resources/Skills/mozi/{SKILL.md,mozi.mjs} "$resources/Skills/mozi/"
cp -R Sources/Mowen/TerminalKit "$resources/"
cp -R Sources/ChatCore/Localization/*.lproj "$resources/"
bash scripts/prepare-pi.sh "$resources/Pi" "${1:-}"
"$resources/Pi/bin/node" scripts/pi-login-page.mjs "$resources/Pi"
cp Sources/ChatCore/Brand/*.png "$resources/Brand/"
defaultIcon="$resources/Brand/IconClayLight.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$defaultIcon" --out "$icons/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$defaultIcon" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$resources/Mowen.icns"
chmod -R a+rX "$app"
plutil -lint "$app/Contents/Info.plist"
if [[ -n "${MOWEN_SIGN_IDENTITY:-}" ]]; then
    bash scripts/sign-pi-macos.sh "$resources/Pi"
    codesign --force --options runtime --timestamp --sign "$MOWEN_SIGN_IDENTITY" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
if [[ -e dist/Mowen.app ]]; then mv dist/Mowen.app "$stage/previous.app"; fi
mv "$app" dist/Mowen.app
echo "已生成 dist/Mowen.app"
