#!/bin/bash
# No arguments means a signed, stapled release. Test packages always have a distinct name.
set -euo pipefail
cd "$(dirname "$0")/.."
release=1
name=Mowen-universal
case "${1:-}" in
    "") : "${MOWEN_SIGN_IDENTITY:?缺少 Developer ID Application 签名身份}"
        : "${MOWEN_NOTARY_PROFILE:?缺少 notarytool 钥匙串凭据名称}"
        [[ "$MOWEN_SIGN_IDENTITY" != "-" ]] || exit 2 ;;
    --test) release=0; name=Mowen-test-universal; unset MOWEN_SIGN_IDENTITY ;;
    *) echo "用法：bash scripts/package-macos.sh [--test]" >&2; exit 2 ;;
esac
bash scripts/build-macos.sh --universal
stage=$(mktemp -d "$PWD/dist/.package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/image"
app="$stage/image/Mowen.app"
dmg="$stage/$name.dmg"
ditto dist/Mowen.app "$app"
ln -s /Applications "$stage/image/Applications"
cp Resources/安装说明.txt "$stage/image/"
if ((release)); then
    codesign -dv --verbose=4 "$app" 2>&1 | grep '^Authority=Developer ID Application:'
    ditto -c -k --keepParent "$app" "$stage/Mowen.zip"
    xcrun notarytool submit "$stage/Mowen.zip" --keychain-profile "$MOWEN_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose "$app"
fi
hdiutil create -quiet -volname "墨问" -srcfolder "$stage/image" -format UDZO "$dmg"
if ((release)); then
    codesign --timestamp --sign "$MOWEN_SIGN_IDENTITY" "$dmg"
    xcrun notarytool submit "$dmg" --keychain-profile "$MOWEN_NOTARY_PROFILE" --wait
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    spctl --assess --type open --context context:primary-signature --verbose "$dmg"
fi
hdiutil verify "$dmg"
bash scripts/check-image.sh "$dmg"
mv "$dmg" dist/
(cd dist && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")
echo "已生成 dist/$name.dmg"
