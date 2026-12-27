#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Public entry point. Run only a complete copy of the pinned release installer.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

main() {
    expected=542a502429d0347932efb90bae48d9992c9c6441e9b5bcfea760b6851f4f9c00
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
