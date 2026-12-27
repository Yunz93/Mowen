#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
image="${1:?请提供 DMG 文件}"
format=$(hdiutil imageinfo -plist "$image" | plutil -extract Format raw -)
if [[ "$format" != ULMO ]]; then
    echo "期望 LZMA (ULMO) 镜像，实际为 $format" >&2
    exit 1
fi
mount_point=$(mktemp -d "${TMPDIR:-/tmp}/mowen-check.XXXXXXXX")
mounted=0
cleanup() {
    if ((mounted)); then hdiutil detach "$mount_point" -quiet; fi
    rmdir "$mount_point"
}
trap cleanup EXIT
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount_point" "$image"
mounted=1
app="$mount_point/Mowen.app"
test "$(readlink "$mount_point/Applications")" = /Applications
test -s "$mount_point/安装说明.txt"
test -x "$app/Contents/MacOS/Mowen"
codesign --verify --strict "$app"
for cpu in arm64 x86_64; do
    lipo "$app/Contents/MacOS/Mowen" -verify_arch "$cpu"
    lipo "$app/Contents/Resources/Pi/bin/node" -verify_arch "$cpu"
done
for file in LICENSE NOTICE BRANDING.md SOURCE.txt Pi/LICENSE \
    Mowen.icns TerminalKit/{index.html,shell.js,xterm.js,xterm.css,addon-fit.js,LICENSE-xterm,LICENSE-addon-fit} Brand/IconClayLight.png Brand/MarkClayDark.png Pi/package.json Pi/package-lock.json Pi/PI-LICENSE Pi/pi-admin.mjs Pi/bin/node Pi/node_modules/@earendil-works/pi-coding-agent/dist/index.js; do
    test -s "$app/Contents/Resources/$file"
done
test "$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")" = 14.0
