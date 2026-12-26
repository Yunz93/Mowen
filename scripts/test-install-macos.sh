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
if [[ $# -gt 0 ]]; then
    HOME="$home" LC_ALL=en_US.UTF-8 /bin/bash -s -- --dmg "$1" < "$installer" > "$home/result"
    grep -Fq "Installed at $app" "$home/result"
    test -x "$app/Contents/MacOS/Mowen"
    codesign --verify --deep --strict "$app"
else
    mkdir "$app"
fi
reject "Nothing was overwritten" --dmg "$home/bad image.dmg"
test "$(ls -A "$apps")" = Mowen.app
echo "Installer checks passed."
