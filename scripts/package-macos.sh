#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Keep notarized releases, pre-signed local builds and test images separate.
set -euo pipefail
mode=notarize
source_app=dist/Mowen.app
name=Mowen-universal
case "$#:${1:-}" in
    0:) : "${MOWEN_NOTARY_PROFILE:?缺少 notarytool 钥匙串凭据名称}" ;;
    1:--test) mode=test; name=Mowen-test-universal; unset MOWEN_SIGN_IDENTITY ;;
    2:--signed-app)
        mode=signed
        name=Mowen-signed-universal
        [[ -f "$2/Contents/Info.plist" ]] || { echo "缺少应用的 Info.plist" >&2; exit 2; }
        source_app=$(cd "$2" && pwd -P)
        ;;
    *) echo "用法：bash scripts/package-macos.sh [--test | --signed-app Mowen.app]" >&2; exit 2 ;;
esac
if [[ "$mode" != test ]]; then
    : "${MOWEN_SIGN_IDENTITY:?缺少 Developer ID Application 签名身份}"
    [[ "$MOWEN_SIGN_IDENTITY" != "-" ]] || exit 2
fi
cd "$(dirname "$0")/.."
if [[ "$mode" != signed ]]; then
    bash scripts/build-macos.sh --universal
fi
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/.package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/image"
app="$stage/image/Mowen.app"
dmg="$stage/$name.dmg"
ditto "$source_app" "$app"
ln -s /Applications "$stage/image/Applications"
if [[ "$mode" == signed ]]; then
    printf '%s\n%s\n\n' '已签名，未经 Apple 公证。macOS 可能会阻止首次打开。' \
        'Signed without Apple notarization. macOS may block first launch.' > "$stage/image/安装说明.txt"
fi
cat Resources/安装说明.txt >> "$stage/image/安装说明.txt"
if [[ "$mode" != test ]]; then
    codesign --verify --deep --strict "$app"
    [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == com.yunz93.mowen.chat ]]
    codesign -dv --verbose=4 "$app" 2>&1 | grep '^Authority=Developer ID Application:'
fi
if [[ "$mode" == notarize ]]; then
    ditto -c -k --keepParent "$app" "$stage/Mowen.zip"
    xcrun notarytool submit "$stage/Mowen.zip" --keychain-profile "$MOWEN_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose "$app"
fi
# Finalize the filesystem first so the LZMA encoder only sees the finished image.
hdiutil create -quiet -volname "墨问" -srcfolder "$stage/image" -format UDRO "$stage/source.dmg"
hdiutil convert -quiet "$stage/source.dmg" -format ULMO -o "$dmg"
if [[ "$mode" != test ]]; then
    codesign --timestamp --sign "$MOWEN_SIGN_IDENTITY" "$dmg"
    codesign --verify --strict "$dmg"
fi
if [[ "$mode" == notarize ]]; then
    xcrun notarytool submit "$dmg" --keychain-profile "$MOWEN_NOTARY_PROFILE" --wait
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    spctl --assess --type open --context context:primary-signature --verbose "$dmg"
fi
hdiutil verify "$dmg"
bash scripts/check-image.sh "$dmg"
if [[ "$mode" != test ]]; then
    bash scripts/package-updates.sh --app "$app"
fi
mv "$dmg" dist/
(cd dist && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")
echo "已生成 dist/$name.dmg"
