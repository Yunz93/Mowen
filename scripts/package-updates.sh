#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Produce the two independent, strictly versioned GitHub Release updates.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-}
input=${2:-}
out="$PWD/dist"
case "$mode" in
    --app) pi="$input/Contents/Resources/Pi" ;;
    --engine) pi="$input" ;;
    --test) pi="$input/Contents/Resources/Pi"; out="$PWD/.build/test-updates" ;;
    *) echo "用法：bash scripts/package-updates.sh --app Mowen.app | --engine Pi | --test Mowen.app" >&2; exit 2 ;;
esac
mkdir -p "$out"
stage=$(mktemp -d "$out/.updates.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
api=1
team='anchor apple generic and certificate leaf[subject.OU] = "NJJXASUWWK" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
version_pattern='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
verify_universal() {
    local cpu
    for cpu in arm64 x86_64; do
        lipo "$1" -verify_arch "$cpu"
    done
}
if [[ "$mode" != --test ]]; then
    : "${MOWEN_SIGN_IDENTITY:?缺少 Developer ID 签名身份}"
    verify_universal "$pi/bin/node"
fi
if [[ "$mode" != --engine ]]; then
    [[ "${input##*/}" == Mowen.app ]]
    version=$(plutil -extract CFBundleShortVersionString raw "$input/Contents/Info.plist")
    [[ "$version" =~ $version_pattern ]]
    codesign --verify --deep --strict "$input"
    if [[ "$mode" != --test ]]; then
        codesign --verify --strict -R="$team and identifier \"com.yunz93.mowen.chat\"" "$input"
        verify_universal "$input/Contents/MacOS/Mowen"
    fi
    zip="Mowen-$version-universal.zip"
    ditto -c -k --keepParent "$input" "$stage/$zip"
    (cd "$stage" && shasum -a 256 "$zip" > "$zip.sha256")
fi
engine=$(plutil -extract version raw "$pi/node_modules/@earendil-works/pi-coding-agent/package.json")
[[ "$engine" =~ $version_pattern && -x "$pi/bin/node" && -f "$pi/pi-admin.mjs" ]]
bundle="$stage/MowenPi.bundle"
mkdir -p "$bundle/Contents/Resources"
ditto "$pi" "$bundle/Contents/Resources/Pi"
bash scripts/bundle-notices.sh "$bundle/Contents/Resources"
cat > "$bundle/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.yunz93.mowen.pi</string>
<key>CFBundlePackageType</key><string>BNDL</string>
<key>CFBundleVersion</key><string>$engine</string>
<key>CFBundleShortVersionString</key><string>$engine</string>
<key>MowenEngineAPI</key><integer>$api</integer>
</dict></plist>
EOF
if [[ "$mode" == --test ]]; then
    codesign --force --sign - "$bundle"
else
    if [[ "$mode" == --engine ]]; then
        bash scripts/sign-pi-macos.sh "$bundle/Contents/Resources/Pi"
    fi
    codesign --force --timestamp --sign "$MOWEN_SIGN_IDENTITY" "$bundle"
    codesign --verify --strict -R="$team and identifier \"com.yunz93.mowen.pi\"" "$bundle"
fi
codesign --verify --deep --strict "$bundle"
archive="Mowen-Pi-$engine-api$api-universal.zip"
ditto -c -k --keepParent "$bundle" "$stage/$archive"
digest=$(shasum -a 256 "$stage/$archive" | cut -d' ' -f1)
printf '{"version":"%s","api":%s,"sha256":"%s"}\n' "$engine" "$api" "$digest" > "$stage/Mowen-Pi-api$api.json"
mv "$stage/"*.zip "$stage/"*.json "$out/"
if [[ "$mode" != --engine ]]; then mv "$stage/$zip.sha256" "$out/"; fi
echo "已生成更新包 ${out}，Pi $engine (API $api)"
