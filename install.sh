#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Public entry point. Run only a complete copy of the pinned release installer.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

main() {
    expected=dc388bb051b3964aed6d1e89a9e1b29d56fa54c9f86f0e97b4b41f02e1016b18
    script=$(mktemp "${TMPDIR:-/tmp}/mowen-install.XXXXXXXX")
    trap 'rm -f -- "$script"' EXIT
    for source in "https://mowen.yunz93.dev/install.sh" \
                  "https://raw.githubusercontent.com/Yunz93/Mowen/main/scripts/install-macos.sh"; do
        if curl -qfsL --proto '=https' --proto-redir '=https' --max-time 20 -o "$script" "$source" &&
           [[ $(shasum -a 256 "$script" | cut -d' ' -f1) == "$expected" ]]; then
            /bin/bash "$script" "$@"
            return
        fi
    done
    case "${LC_ALL:-${LANG:-}}" in
        zh*) echo '无法下载或验证墨问安装脚本，请稍后重试。' >&2 ;;
        *) echo 'Could not download or verify the Mowen installer. Please try again later.' >&2 ;;
    esac
    return 1
}

main "$@"
