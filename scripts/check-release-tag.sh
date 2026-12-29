#!/bin/bash
# 仅接受指向当前主线构建的正式标签，兼容附注标签。
set -euo pipefail
tag=${1:?缺少正式标签}
version=${2:?缺少应用版本}
[[ $tag =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ && "$tag" == "v$version" ]] || exit 1
repo="repos/${GITHUB_REPOSITORY:?}"
[[ $(gh api "$repo/commits/main" --jq .sha) == "${GITHUB_SHA:?}" ]] || exit 1
[[ $(gh api "$repo/commits/refs/tags/$tag" --jq .sha) == "$GITHUB_SHA" ]] || exit 1
