#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# A completed submission can still be Invalid. Never staple a rejected build.
set -euo pipefail
input=${1:?缺少待公证文件}
target=${2:?缺少装订目标}
profile=${MOWEN_NOTARY_PROFILE:?缺少公证凭据名称}
case "$target" in
    *.app) assess=(--type execute) ;;
    *.dmg) assess=(--type open --context context:primary-signature) ;;
    *) exit 2 ;;
esac
result=$(xcrun notarytool submit "$input" --keychain-profile "$profile" --wait --timeout 45m --output-format json)
id=$(plutil -extract id raw - <<< "$result")
status=$(plutil -extract status raw - <<< "$result")
echo "Apple 公证 $id · $status"
if [[ "$status" != Accepted ]]; then
    xcrun notarytool log "$id" --keychain-profile "$profile" >&2 || true
    exit 1
fi
xcrun stapler staple "$target"
xcrun stapler validate "$target"
spctl --assess --verbose "${assess[@]}" "$target"
