#!/bin/bash
set -euo pipefail
export GITHUB_SHA=expected GITHUB_REPOSITORY=Yunz93/Mowen
gh() {
  case "$2" in
    repos/Yunz93/Mowen/commits/main) echo "${MAIN:-expected}" ;;
    repos/Yunz93/Mowen/commits/refs/tags/v1.2.3) echo "${TAG_SHA:-expected}" ;;
    *) return 1 ;;
  esac
}
export -f gh
check() { bash scripts/check-release-tag.sh "$@"; }
check v1.2.3 1.2.3
for bad in v1.2.3-beta.1 v1.02.3 v1.2.4; do
  if check "$bad" 1.2.3; then exit 1; fi
done
if MAIN=moved bash scripts/check-release-tag.sh v1.2.3 1.2.3 || TAG_SHA=moved bash scripts/check-release-tag.sh v1.2.3 1.2.3; then exit 1; fi
echo '正式标签、版本和提交校验通过'
if [[ $(uname -s) == Darwin ]]; then
    plist=$(mktemp)
    trap 'rm -f "$plist"' EXIT
    plutil -create xml1 "$plist"
    plutil -insert CFBundleShortVersionString -string 2.0.0 "$plist"
    [[ $(bash scripts/release-version.sh "$plist") == 2.0.0 ]]
    plutil -insert MowenBeta -string 10 "$plist"
    [[ $(bash scripts/release-version.sh "$plist") == 2.0.0-beta.10 ]]
    for bad in 0 01 1/2 2.1; do
        plutil -replace MowenBeta -string "$bad" "$plist"
        if bash scripts/release-version.sh "$plist"; then exit 1; fi
    done
    echo 'Beta 构建版本检查通过'
fi
