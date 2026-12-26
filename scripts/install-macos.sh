#!/bin/bash
# Temporary installer for the signed, unnotarized Mowen 1.0.1 universal release.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

version=1.0.1
file="Mowen-$version-universal.dmg"
url="https://github.com/Yunz93/Mowen/releases/download/v$version/$file"
sha256=15d8cd43fea20410124f188203fa159f111f65efae21cf304ed0d3393579d071
signer='anchor apple generic and certificate leaf[subject.OU] = "NJJXASUWWK" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'

message() {
    case "${LC_ALL:-${LANG:-}}" in
        zh*) printf '%s\n' "$1" ;;
        *) printf '%s\n' "$2" ;;
    esac
}
fail() { message "$@" >&2; exit 1; }

cleanup() {
    if ((mounted)); then hdiutil detach -quiet "$mount" || return; fi
    # Only remove this run's private staging directory after a successful detach.
    rm -R -- "$work"
}

# Only the known missing notarization is expected. Preserve all system security settings.
assess() {
    local result
    if result=$(LC_ALL=C spctl --assess --verbose=2 "$@" 2>&1); then return; fi
    if ! grep -qx 'source=Unnotarized Developer ID' <<< "$result"; then
        printf '%s\n' "$result" >&2
        fail "系统安全检查异常，已停止安装。" "Unexpected macOS security decision. Installation stopped."
    fi
}

# Parse the entire installer before starting a piped download.
main() {
    case "$#:${1:-}" in
        0:) ;;
        2:--dmg) [[ -f "$2" ]] || fail "找不到安装包。" "Disk image not found." ;;
        *) fail "用法：bash install-macos.sh [--dmg 文件路径]" "Usage: bash install-macos.sh [--dmg path]" ;;
    esac
    [[ $EUID != 0 ]] || fail "请勿使用 sudo。" "Run without sudo."
    [[ $(uname -s) == Darwin && $(sw_vers -productVersion | cut -d. -f1) -ge 14 ]] ||
        fail "需要 macOS 14 或更高版本。" "Requires macOS 14 or later."
    [[ ${HOME:-} == /* && -d "$HOME" ]] || fail "找不到主目录。" "Home directory not found."
    apps="$HOME/Applications"
    dest="$apps/Mowen.app"
    [[ ! -e "$dest" && ! -L "$dest" ]] ||
        fail "已存在 ${dest}，请先退出并移走旧版。未覆盖任何文件。" "Quit Mowen and move $dest aside first. Nothing was overwritten."

    message "墨问 $version 已签名，未经 Apple 公证。若系统报告恶意软件或损坏，请停止安装。" \
            "Mowen $version is signed but not notarized. Stop if macOS reports malware or damage."
    mkdir -p "$apps"
    work=$(mktemp -d "$apps/.mowen-install.XXXXXXXX")
    mount="$work/volume"
    image="$work/$file"
    app="$work/Mowen.app"
    mounted=0
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM

    if (($#)); then
        cp -- "$2" "$image"
    else
        message "正在从 GitHub 下载墨问…" "Downloading Mowen from GitHub…"
        curl -q -fL --proto '=https' --proto-redir '=https' --retry 2 --connect-timeout 20 \
            --max-time 600 --progress-bar -o "$image" "$url"
    fi
    message "正在验证 SHA-256 和 Developer ID 签名…" "Checking SHA-256 and Developer ID signatures…"
    (cd "$work" && printf '%s  %s\n' "$sha256" "$file" | shasum -a 256 -c -) ||
        fail "安装包与发行版不符，已停止。" "The image does not match the release. Installation stopped."
    codesign --verify --strict -R="$signer" "$image"

    assess --type open --context context:primary-signature "$image"
    message "正在挂载镜像，复制并验证应用，请稍候…" "Mounting the image, copying and verifying Mowen…"
    mkdir "$mount"
    hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$image"
    mounted=1
    ditto "$mount/Mowen.app" "$app"
    codesign --verify --strict --deep "$app"
    codesign --verify --strict -R="$signer and identifier \"com.yunz93.mowen.chat\"" "$app"
    [[ $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist") == "$version" ]] ||
        fail "应用版本不符。" "Unexpected app version."
    assess --type execute "$app"
    hdiutil detach -quiet "$mount"
    mounted=0
    mv -n "$app" "$apps/"
    [[ ! -e "$app" && -d "$dest" ]] || fail "目标已存在，未覆盖。" "Destination already exists. Nothing was overwritten."
    message "已安装到 ${dest}。请在访达中打开墨问。" "Installed at $dest. Open Mowen in Finder."
    message "若仅提示无法验证，确认来源后可在「系统设置 → 隐私与安全性」中选择「仍要打开」。" \
            "For an unverified-app warning only, verify the source, then use System Settings → Privacy & Security → Open Anyway."
}

main "$@"
