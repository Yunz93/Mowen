#!/bin/bash
# Public entry point. Run only a complete copy of the pinned release installer.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

main() {
    version=1.0.2
    expected=ced7b0512c4bf4e839e978dc3f72df45c233084383ae18df96108376b93c1470
    script=$(mktemp "${TMPDIR:-/tmp}/mowen-install.XXXXXXXX")
    trap 'rm -f -- "$script"' EXIT
    for source in "https://mowen.yunz93.dev/install.sh" \
                  "https://raw.githubusercontent.com/Yunz93/Mowen/v$version/scripts/install-macos.sh"; do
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
