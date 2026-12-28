#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Sign only the staged runtime, before the enclosing app or update bundle.
set -euo pipefail
pi=${1:?缺少内置 Pi 目录}
identity=${MOWEN_SIGN_IDENTITY:?缺少 Developer ID Application 签名身份}
[[ "$identity" != "-" && -f "$pi/bin/node" && ! -L "$pi/bin/node" && -d "$pi/node_modules" ]] || exit 2
team='anchor apple generic and certificate leaf[subject.OU] = "NJJXASUWWK" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
sign_binary() {
    local file=$1
    shift
    codesign --force --options runtime --timestamp --sign "$identity" "$@" "$file"
    codesign --verify --strict --all-architectures -R="$team" "$file"
}
# The locked Pi tree also includes Linux, Windows and WASM libraries.
while IFS= read -r -d '' file; do
    case "$(file -b "$file")" in
        Mach-O*) sign_binary "$file" ;;
    esac
done < <(find "$pi/node_modules" -type f \( -name '*.node' -o -name '*.dylib' -o -name '*.so' -o -perm +111 \) -print0)
sign_binary "$pi/bin/node" --entitlements "$(dirname "$0")/../Resources/Node.entitlements"
