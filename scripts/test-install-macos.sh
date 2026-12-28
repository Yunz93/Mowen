#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Regression checks for the standalone installer. Supply a release DMG for the full copy test.
set -euo pipefail
cd "$(dirname "$0")/.."
installer=scripts/install-macos.sh
home=$(mktemp -d "${TMPDIR:-/tmp}/mowen-test.XXXXXXXX")
trap 'rm -R -- "$home"' EXIT
apps="$home/Applications"
app="$apps/Mowen.app"
export MOWEN_INSTALL_DIR="$apps"
unset DMG_FILE RELEASE_TAG

# Test the copyable command with a fixture installer and simulated HTTP responses.
digest=$(shasum -a 256 "$installer" | cut -d' ' -f1)
grep -Fqx "    expected=$digest" install.sh
entry=https://raw.githubusercontent.com/Yunz93/Mowen/main/install.sh
primary=https://mowen.yunz93.dev/install.sh
mirror="https://raw.githubusercontent.com/Yunz93/Mowen/main/scripts/install-macos.sh"
bootstrap="curl -fsSL $entry | bash"
for readme in README.md README.zh-CN.md; do grep -Fqx "$bootstrap" "$readme"; done
cat > "$home/fixture" <<'FIXTURE'
if [[ "$scenario" == rejected ]]; then exit 7; fi
echo installed
FIXTURE
fixture_digest=$(shasum -a 256 "$home/fixture" | cut -d' ' -f1)
sed -e '/^export PATH=/d' -e "s/$digest/$fixture_digest/" install.sh > "$home/entry"
cat > "$home/curl" <<'CURL'
#!/bin/bash
url=${!#}
echo "$url" >> "$HOME/requests"
if [[ $url == https://raw.githubusercontent.com/Yunz93/Mowen/main/install.sh ]]; then
    cat "$HOME/entry"
    exit
fi
while [[ $# -gt 0 && $1 != -o ]]; do shift; done
[[ $1 == -o ]] || exit 2
case "$scenario:$url" in
    failed:*|fallback:https://mowen.yunz93.dev/*) echo 'echo partial' > "$2"; exit 22 ;;
    invalid:*|stale:https://mowen.yunz93.dev/*) echo 'echo wrong' > "$2" ;;
    *) cp "$HOME/fixture" "$2" ;;
esac
CURL
chmod +x "$home/curl"
for shell in /bin/bash /bin/zsh; do
    for scenario in success fallback stale failed invalid rejected; do
        : > "$home/requests"
        code=0
        result=$(HOME="$home" PATH="$home:$PATH" scenario="$scenario" "$shell" -fc "$bootstrap" 2>"$home/diagnostic") || code=$?
        case "$scenario" in
            success|fallback|stale) test "$code:$result" = "0:installed" ;;
            failed|invalid) test "$code:$result" = "1:" ;;
            rejected) test "$code:$result" = "7:" ;;
        esac
        case "$scenario" in
            success|rejected) printf '%s\n' "$entry" "$primary" ;;
            *) printf '%s\n' "$entry" "$primary" "$mirror" ;;
        esac | cmp - "$home/requests"
    done
done

reject() {
    local expected="$1"
    shift
    if HOME="$home" LC_ALL=C /bin/bash "$installer" "$@" > "$home/result" 2>&1; then
        echo "Expected failure: $expected" >&2
        exit 1
    fi
    grep -Fq "$expected" "$home/result" || { cat "$home/result"; exit 1; }
}

# A connection interrupted inside main must not start an installation.
sed '/^    mkdir -p "\$apps"/q' "$installer" > "$home/partial.sh"
if HOME="$home" /bin/bash < "$home/partial.sh" 2>/dev/null; then exit 1; fi
test ! -e "$apps"
reject "Usage:" --unknown
reject "Disk image not found" --dmg "$home/missing"
printf 'invalid' > "$home/bad image.dmg"
reject "does not match" --dmg "$home/bad image.dmg"
test -z "$(ls -A "$apps")"
ln -s "$home/missing" "$app"
reject "Nothing was overwritten" --dmg "$home/bad image.dmg"
test "$(readlink "$app")" = "$home/missing"
unlink "$app"
mkdir "$apps/.mowen-install.lock"
reject "Cannot acquire" --dmg "$home/bad image.dmg"
rmdir "$apps/.mowen-install.lock"
mkdir "$app"
reject "Nothing was overwritten" --dmg "$home/bad image.dmg"
rmdir "$app"

sed '/^main "\$@"$/d' "$installer" > "$home/functions.sh"

resolve_case() (
    source "$home/functions.sh"
    export LC_ALL=C
    curl() {
        case "${!#}" in
            "$releases/latest") echo "$releases/tag/v2.0.3" ;;
            "$releases/download/v2.0.3/Mowen-2.0.3-universal.dmg.sha256")
                echo "$sha256  $checksum_name" ;;
            *) exit 11 ;;
        esac
    }
    resolve_release "${1:-}"
    test "$version" = 2.0.3
    test "$url" = "$releases/download/v2.0.3/Mowen-2.0.3-universal.dmg"
)
checksum_name=Mowen-2.0.3-universal.dmg
resolve_case
RELEASE_TAG=2.0.3 resolve_case
resolve_case "$home/带 空格的路径/Mowen-2.0.3-universal.dmg"
RELEASE_TAG=v2.0.3 resolve_case "$home/Mowen-1.0.2-universal.dmg"
(
    source "$home/functions.sh"
    curl() { exit 11; }
    resolve_release "$home/Mowen-1.0.2-universal.dmg"
    test "$version" = 1.0.2
)
for tag in '' '1.2.3-rc.1' '01.2.3'; do
    image="$home/Mowen-$tag-universal.dmg"
    printf invalid > "$image"
    reject "Only stable" --dmg "$image"
done
if checksum_name=unrelated.dmg resolve_case > "$home/error" 2>&1; then exit 1; fi
grep -q "Invalid release checksum" "$home/error"
RELEASE_TAG=v2.0.3-beta reject "Only stable" --dmg "$home/bad image.dmg"
(
    source "$home/functions.sh"
    unset MOWEN_INSTALL_DIR
    HOME="$home"
    mkdir "$app"
    test "$(install_directory)" = "$apps"
    rmdir "$app"
)

# Test the actual rename and cleanup paths, including a competing writer.
swap_case() (
    source "$home/functions.sh"
    apps="$home/$mode"
    dest="$apps/Mowen.app"
    lock="$apps/.mowen-install.lock"
    work="$apps/work"
    backup="$work/previous/Mowen.app"
    app="$work/Mowen.app"
    mounted=0
    committed=0
    mkdir -p "$dest" "$lock" "$app"
    echo old > "$dest/version"
    echo new > "$app/version"
    previous_id=$(identity "$dest")
    trap cleanup EXIT
    mv() {
        if [[ "$2" == "$app" ]]; then
            case "$mode" in
                failure) return 1 ;;
                conflict) mkdir "$dest"; echo other > "$dest/version" ;;
                interrupted) exit 130 ;;
            esac
        fi
        command mv "$@"
    }
    install_bundle || exit 1
)
for mode in success failure conflict interrupted; do
    code=0
    swap_case > "$home/swap.log" 2>&1 || code=$?
    test ! -e "$home/$mode/.mowen-install.lock"
    value=$(cat "$home/$mode/Mowen.app/version")
    case "$mode" in
        success) test "$code:$value" = 0:new ;;
        failure) test "$code:$value" = 1:old ;;
        interrupted) test "$code:$value" = 130:old ;;
        conflict)
            test "$code:$value" = 1:other
            test "$(cat "$home/conflict/work/previous/Mowen.app/version")" = old
            test ! -e "$home/conflict/Mowen.app/Mowen.app"
            continue ;;
    esac
    test ! -e "$home/$mode/work"
done

# Exercise launch decisions without sending test dialogs to the user's desktop.
launch_case() (
    source "$home/functions.sh"
    dest="$home"
    export LC_ALL=C
    open() {
        echo "$*" >> "$home/calls"
        [[ "$1" != "$dest" || "$mode" == success ]]
    }
    spctl() {
        case "$mode" in
            other) return 0 ;;
            unnotarized) echo 'source=Unnotarized Developer ID'; return 3 ;;
            revoked) echo 'source=revoked'; return 3 ;;
            error) echo 'source=Unnotarized Developer ID'; return 1 ;;
            *) return 1 ;;
        esac
    }
    launch_mowen
)
for mode in success unnotarized other revoked error; do
    : > "$home/calls"
    if launch_case > "$home/launch" 2>&1; then
        test "$mode" = success
    else
        test "$mode" != success
    fi
    test "$(head -1 "$home/calls")" = "$home"
    if [[ "$mode" == unnotarized ]]; then
        grep -q '^x-apple.systempreferences:' "$home/calls"
    else
        test "$(cat "$home/calls")" = "$home"
    fi
done

if [[ $# -gt 0 ]]; then
    OPEN_APP=0 HOME="$home" LC_ALL=en_US.UTF-8 /bin/bash -s -- --dmg "$1" < "$installer" > "$home/result"
    grep -Fq "Installed at $app" "$home/result"
    grep -Fq "Preparing to install Mowen" "$home/result"
    if grep -Fq "not notarized" "$home/result"; then exit 1; fi
    if grep -Fq "Starting Mowen" "$home/result"; then exit 1; fi
    test -x "$app/Contents/MacOS/Mowen"
    codesign --verify --deep --strict "$app"
    xattr -rs "$app" > "$home/attrs"
    if grep -q ': com.apple.quarantine$' "$home/attrs"; then exit 1; fi
    before=$(stat -f '%d:%i' "$app")
    reject "does not match" --dmg "$home/bad image.dmg"
    test "$(stat -f '%d:%i' "$app")" = "$before"
    OPEN_APP=0 HOME="$home" LC_ALL=C DMG_FILE="$1" /bin/bash "$installer" > "$home/result"
    grep -Fq "Updating the existing" "$home/result"
    test "$(stat -f '%d:%i' "$app")" != "$before"
    codesign --verify --deep --strict "$app"
    test "$(ls -A "$apps")" = Mowen.app
fi
echo "Installer checks passed."
