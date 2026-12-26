#!/bin/bash
# Regression checks for the standalone installer. Supply a release DMG for the full copy test.
set -euo pipefail
cd "$(dirname "$0")/.."
installer=scripts/install-macos.sh
home=$(mktemp -d "${TMPDIR:-/tmp}/mowen-test.XXXXXXXX")
trap 'rm -R -- "$home"' EXIT
apps="$home/Applications"
app="$apps/Mowen.app"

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

# Exercise launch decisions without sending test dialogs to the user's desktop.
sed '/^main "\$@"$/d' "$installer" > "$home/functions.sh"
launch_case() (
    source "$home/functions.sh"
    dest="$home"
    export LC_ALL=C
    open() {
        echo "$*" >> "$home/calls"
        [[ "$1" != -n || "$mode" == success ]]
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
    test "$(head -1 "$home/calls")" = "-n $home"
    if [[ "$mode" == unnotarized ]]; then
        grep -q '^x-apple.systempreferences:' "$home/calls"
    else
        test "$(cat "$home/calls")" = "-n $home"
    fi
done

if [[ $# -gt 0 ]]; then
    OPEN_APP=0 HOME="$home" LC_ALL=en_US.UTF-8 /bin/bash -s -- --dmg "$1" < "$installer" > "$home/result"
    grep -Fq "Installed at $app" "$home/result"
    if grep -Fq "Starting Mowen" "$home/result"; then exit 1; fi
    test -x "$app/Contents/MacOS/Mowen"
    codesign --verify --deep --strict "$app"
    xattr -rs "$app" > "$home/attrs"
    if grep -q ': com.apple.quarantine$' "$home/attrs"; then exit 1; fi
else
    mkdir "$app"
fi
reject "Nothing was overwritten" --dmg "$home/bad image.dmg"
test "$(ls -A "$apps")" = Mowen.app
echo "Installer checks passed."
