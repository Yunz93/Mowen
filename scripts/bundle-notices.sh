#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Copy Mowen notices before signing, alongside (never over) vendor licenses.
set -euo pipefail
resources="${1:?缺少目标资源目录}"
repo=https://github.com/Yunz93/Mowen
cp LICENSE NOTICE BRANDING.md "$resources/"
{
    echo 'Mowen / 墨问 — Mozilla Public License 2.0'
    echo 'Source code / 项目源码'
    if [[ -e .git ]] && revision=$(git rev-parse --verify HEAD 2>/dev/null) &&
        status=$(git status --porcelain --untracked-files=normal) && [[ -z "$status" ]]; then
        echo "$repo/tree/$revision"
        echo "$repo/archive/$revision.zip"
    else
        echo "$repo"
        echo 'Local build. Obtain the exact source, including changes, from the distributor.'
        echo '本地构建。请向分发者获取含全部修改的对应源码。'
    fi
} > "$resources/SOURCE.txt"
