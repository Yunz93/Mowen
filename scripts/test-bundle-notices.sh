#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Verify source attribution in an isolated checkout and an unversioned tree.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mowen-notices.XXXXXXXX")
trap 'rm -f "$tmp"/{out,src}/{LICENSE,NOTICE,BRANDING.md,SOURCE.txt}; rmdir "$tmp"/{out,src} "$tmp"' EXIT
mkdir "$tmp/src" "$tmp/out"
cp LICENSE NOTICE BRANDING.md "$tmp/src/"
script="$PWD/scripts/bundle-notices.sh"
(
    cd "$tmp/src"
    bash "$script" "$tmp/out"
    grep -Fq 'Local build' "$tmp/out/SOURCE.txt"
)
bash "$script" "$tmp/out"
for file in LICENSE NOTICE BRANDING.md; do
    cmp "$file" "$tmp/out/$file"
done
if [[ -e .git && -z "$(git status --porcelain)" ]]; then
    grep -Fxq "https://github.com/Yunz93/Mowen/archive/$(git rev-parse HEAD).zip" "$tmp/out/SOURCE.txt"
else
    grep -Fq 'Local build' "$tmp/out/SOURCE.txt"
fi
echo '授权声明和源码获取方式检查通过。'
