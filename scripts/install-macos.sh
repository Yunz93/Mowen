#!/bin/bash
# Install or upgrade the signed, unnotarized Mowen universal release.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

releases=https://github.com/Yunz93/Mowen/releases
# Offline fallback for legacy images without a version in their filename.
version=1.0.2
sha256=8d17a09a6fb33557dbc5e0834a2704ae3c3c9cd85d3c443e5b730e16a4afad71
signer='anchor apple generic and certificate leaf[subject.OU] = "NJJXASUWWK" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'

message() {
    case "${LC_ALL:-${LANG:-}}" in
        zh*) printf '%s\n' "$1" ;;
        *) printf '%s\n' "$2" ;;
    esac
}
fail() { message "$@" >&2; exit 1; }

resolve_release() {
    local tag=${RELEASE_TAG:-} latest digest name disk=${1##*/}
    # Use the name only to select the release. Always verify the actual bytes below.
    if [[ -z "$tag" && "$disk" == Mowen-*-universal.dmg ]]; then
        tag=${disk#Mowen-}
        tag=${tag%-universal.dmg}
        [[ -n "$tag" ]] || fail "仅支持正式版本号。" "Only stable release versions are supported."
    fi
    if [[ -z "$tag" && -z "$1" ]]; then
        message "正在查询最新正式版…" "Checking the latest release…"
        latest=$(curl -qfsSIL --proto '=https' --proto-redir '=https' --retry 2 --max-time 30 \
            -o /dev/null -w '%{url_effective}' "$releases/latest")
        tag=${latest#"$releases/tag/"}
    fi
    tag=${tag:-$version}
    [[ "$tag" =~ ^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
        fail "仅支持正式版本号。" "Only stable release versions are supported."
    tag=${tag#v}
    file="Mowen-$tag-universal.dmg"
    url="$releases/download/v$tag/$file"
    if [[ "$tag" != "$version" ]]; then
        digest=$(curl -qfsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 30 "$url.sha256")
        name=${digest#*  }
        sha256=${digest%% *}
        [[ "$name" == "$file" && "$sha256" =~ ^[a-f0-9]{64}$ ]] ||
            fail "发行版校验文件无效。" "Invalid release checksum file."
        version=$tag
    fi
}

exists() { [[ -e "$1" || -L "$1" ]]; }
identity() {
    [[ -d "$1" && ! -L "$1" ]] && stat -f '%d:%i' "$1"
}

install_directory() {
    local user="$HOME/Applications" system=/Applications
    if [[ -n ${MOWEN_INSTALL_DIR:-} ]]; then
        printf '%s\n' "$MOWEN_INSTALL_DIR"
    elif exists "$user/Mowen.app"; then
        printf '%s\n' "$user"
    elif exists "$system/Mowen.app" || [[ -w "$system" ]]; then
        printf '%s\n' "$system"
    else
        printf '%s\n' "$user"
    fi
}

check_target() {
    previous_id=
    if exists "$dest"; then
        previous_id=$(identity "$dest") &&
            [[ -x "$dest/Contents/MacOS/Mowen" ]] &&
            codesign --verify --strict -R="$signer and identifier \"com.yunz93.mowen.chat\"" "$dest" ||
            fail "目标不是已签名的墨问，未覆盖任何文件：$dest" "Not a signed Mowen installation: $dest. Nothing was overwritten."
    fi
}

restore_previous() {
    if ! exists "$dest" && [[ $(identity "$backup") == "$previous_id" ]] &&
        mv -n "$backup" "$apps/" && [[ $(identity "$dest") == "$previous_id" ]]; then
        message "已恢复原版墨问。" "Restored the previous Mowen installation." >&2
        return
    fi
    message "无法自动恢复，原应用保留在 $backup" "Could not restore automatically. Your previous app is at $backup" >&2
}

cleanup() {
    trap '' HUP INT TERM
    if [[ -n ${work:-} ]]; then
        if (( ! committed )) && exists "$backup"; then restore_previous; fi
        if ((mounted)) && hdiutil detach -quiet "$mount"; then mounted=0; fi
        # Keep the entire private directory if a previous copy still needs recovery.
        if (( ! mounted )) && { ((committed)) || ! exists "$backup"; }; then
            rm -R -- "$work" || message "临时目录未清理：$work" "Temporary directory retained: $work" >&2
        fi
    fi
    rmdir "$lock" || message "请检查安装锁：$lock" "Check installer lock: $lock" >&2
}

install_bundle() {
    local candidate_id
    candidate_id=$(identity "$app") || return 1
    if [[ -n "$previous_id" ]]; then
        [[ $(identity "$dest") == "$previous_id" ]] || return 1
        message "正在更新已有的墨问…" "Updating the existing Mowen installation…"
        mkdir "$work/previous" || return 1
        mv -n "$dest" "$work/previous/" || return 1
        [[ $(identity "$backup") == "$previous_id" ]] || return 1
    fi
    # Both bundles have the same basename. Move into the parent directory
    # with no-clobber so a competing Mowen.app cannot become a container.
    if exists "$dest"; then return 1; fi
    mv -n "$app" "$apps/" || return 1
    [[ $(identity "$dest") == "$candidate_id" ]] || return 1
    committed=1
}

# Only the known missing notarization is expected. Preserve all system security settings.
assess() {
    local result code
    unnotarized=0
    if result=$(LC_ALL=C spctl --assess --verbose=2 "$@" 2>&1); then return; else code=$?; fi
    if [[ $code != 3 ]] || ! grep -qx 'source=Unnotarized Developer ID' <<< "$result"; then
        printf '%s\n' "$result" >&2
        fail "系统安全检查异常，已停止安装。" "Unexpected macOS security decision. Installation stopped."
    fi
    unnotarized=1
}

launch_mowen() {
    message "正在启动墨问…" "Starting Mowen…"
    if open "$dest"; then return; fi
    [[ -d "$dest" && ! -L "$dest" ]] ||
        fail "找不到已安装的墨问。请检查系统安全提示。" "Mowen is missing. Check the macOS security alert."
    assess --type execute "$dest"
    if ((unnotarized)); then
        message "仅当系统提示无法验证且你信任来源时，才在「隐私与安全性」中选择「仍要打开」。" \
                "Only for an unverified-app warning, if you trust the source, choose Open Anyway in Privacy & Security."
        open "x-apple.systempreferences:com.apple.preference.security?General" ||
            message "请手动打开「系统设置 → 隐私与安全性」。" "Open System Settings → Privacy & Security manually."
        return 1
    fi
    fail "墨问已安装，但未能自动启动。请从访达打开。" "Mowen is installed but could not start. Try opening it from Finder."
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
    apps=$(install_directory)
    [[ "$apps" == /* && ! -L "$apps" ]] || fail "安装目录无效。" "Invalid installation directory."
    dest="$apps/Mowen.app"

    mkdir -p "$apps"
    lock="$apps/.mowen-install.lock"
    work=
    backup=
    mounted=0
    committed=0
    mkdir "$lock" || fail "无法获取安装锁，请检查目录权限或其他安装任务：$lock" "Cannot acquire $lock. Check permissions or another installation."
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    check_target
    local disk=${2:-${DMG_FILE:-}}
    resolve_release "$disk"
    message "墨问 $version 已签名，未经 Apple 公证。若系统报告恶意软件或损坏，请停止安装。" \
            "Mowen $version is signed but not notarized. Stop if macOS reports malware or damage."
    work=$(mktemp -d "$apps/.mowen-install.XXXXXXXX")
    backup="$work/previous/Mowen.app"
    mount="$work/volume"
    image="$work/$file"
    app="$work/Mowen.app"
    if [[ -n "$disk" ]]; then
        cp -- "$disk" "$image"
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
    message "仅移除已验证的安装包副本和应用的下载隔离标记。" \
            "Removing download quarantine only from the verified image copy and app."
    # Only touch the verified private copy, never the caller's original DMG.
    xattr -drs com.apple.quarantine "$image"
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
    # Keep unrelated metadata and do not follow symlinks out of the bundle.
    xattr -drs com.apple.quarantine "$app"
    codesign --verify --strict --deep "$app"
    hdiutil detach -quiet "$mount"
    mounted=0
    install_bundle || fail "更新失败，未确认安装成功。" "Could not replace Mowen."
    message "已安装到 ${dest}。" "Installed at $dest."
    if [[ ${OPEN_APP:-1} != 0 ]]; then launch_mowen; fi
}

main "$@"
