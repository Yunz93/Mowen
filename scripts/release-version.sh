#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Keep the macOS marketing version numeric. The signed key distinguishes Beta builds.
set -euo pipefail
plist=${1:?缺少 Info.plist}
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
[[ $version =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || exit 1
if plutil -extract MowenBeta xml1 -o - "$plist" >/dev/null 2>&1; then
    beta=$(plutil -extract MowenBeta raw -expect string "$plist")
    [[ $beta =~ ^[1-9][0-9]*$ ]] || exit 1
    version="$version-beta.$beta"
fi
[[ ${#version} -le 32 ]] || exit 1
echo "$version"
