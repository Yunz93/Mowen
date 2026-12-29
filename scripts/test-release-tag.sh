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
