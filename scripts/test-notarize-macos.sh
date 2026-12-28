#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
cd "$(dirname "$0")/.."
export MOWEN_NOTARY_PROFILE=fixture
xcrun() {
    case "$1 $2" in
        'notarytool submit')
            [[ "$*" == *"--keychain-profile fixture --wait"* && "$*" == *"--output-format json"* ]] || return 2
            case "$STATUS" in
                offline) return 1 ;;
                broken) echo '{}' ;;
                *) printf '{"id":"fixture","status":"%s"}\n' "$STATUS" ;;
            esac ;;
        'notarytool log') echo "rejected" ;;
        'stapler staple') echo "staple $3" ;;
        'stapler validate') echo "validate $3"; [[ "$FAIL" != validate ]] || exit 1 ;;
        *) return 1 ;;
    esac
}
spctl() { echo "$*"; [[ "$FAIL" != gatekeeper ]]; }
export -f xcrun spctl
export STATUS FAIL=''
for STATUS in Invalid Rejected broken offline; do
    if log=$(bash scripts/notarize-macos.sh app.zip Test.app 2>&1); then exit 1; fi
    [[ "$log" != *'staple '* ]] || exit 1
done
STATUS=Accepted
for FAIL in validate gatekeeper; do
    if bash scripts/notarize-macos.sh app.zip Test.app >/dev/null; then exit 1; fi
done
FAIL=''
for target in Test.app Test.dmg; do
    log=$(bash scripts/notarize-macos.sh input "$target")
    [[ "$log" == *"staple $target"* && "$log" == *"validate $target"* ]] || exit 1
    case "$target" in
        *.app) [[ "$log" == *"--type execute Test.app"* ]] || exit 1 ;;
        *.dmg) [[ "$log" == *"--type open --context context:primary-signature Test.dmg"* ]] || exit 1 ;;
    esac
done
echo "公证结果、装订、Gatekeeper 回归通过"
