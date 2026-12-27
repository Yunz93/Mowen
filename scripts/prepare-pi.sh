#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Build-time only. The .app never downloads or upgrades its embedded engine.
set -euo pipefail
cd "$(dirname "$0")/.."
target="${1:?runtime output directory}"
arch=$(uname -m)
[[ "$arch" == x86_64 ]] && arch=x64
flavor=${2:-$arch}
cache="$PWD/.build/pi"
mkdir -p "$cache"
vendor="$PWD/Sources/ChatCore/Pi"
hash=$(cat "$vendor"/package{,-lock}.json "$0" | shasum -a 256 | cut -d' ' -f1)
base="$cache/$hash-$flavor"
prepare_node() {
    local cpu=$1 folder=$2 sha file
    case "$cpu" in
        arm64) sha=a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14 ;;
        x64) sha=584e8ea7a28ae61bd74d550c23883026b6febf7c0def35588a0ff62128875272 ;;
        *) exit 2 ;;
    esac
    file="node-v24.24.0-darwin-$cpu.tar.gz"
    if [[ ! -f "$cache/$file" ]]; then
        curl -q --fail --proto '=https' --retry 2 -o "$folder/$file" "https://nodejs.org/dist/v24.24.0/$file"
        mv "$folder/$file" "$cache/$file"
    fi
    echo "$sha  $cache/$file" | shasum -a 256 -c -
    tar -xzf "$cache/$file" -C "$folder" --strip-components=1
}
if [[ ! -d "$base" ]]; then
    stage=$(mktemp -d "$cache/build.XXXXXXXX")
    prepare_node "$arch" "$stage"
    if [[ "$flavor" == --universal ]]; then
        other=x64
        [[ "$arch" == x64 ]] && other=arm64
        mkdir "$stage/other"
        prepare_node "$other" "$stage/other"
        lipo -create "$stage/bin/node" "$stage/other/bin/node" -output "$stage/node"
        mv "$stage/node" "$stage/bin/node"
    fi
    cp "$vendor"/package{,-lock}.json "$stage/"
    (
        cd "$stage"
        export HOME="$stage" npm_config_userconfig=/dev/null
        bin/node lib/node_modules/npm/bin/npm-cli.js ci --ignore-scripts --no-audit --no-fund --cache "${MOWEN_NPM_CACHE:-$cache/npm}"
        bin/node --input-type=module -e 'import {createAgentSession,createMcpExtension} from "@earendil-works/pi-coding-agent"; if (!createAgentSession || !createMcpExtension) process.exit(1)'
    )
    mkdir "$stage/ready"
    mv "$stage"/{bin,lib,node_modules,LICENSE} "$stage/ready/"
    mv "$stage/ready" "$base"
fi
mkdir -p "$target"
/usr/bin/ditto "$base" "$target"
cp "$vendor"/{package.json,package-lock.json,PI-LICENSE} "$target/"
cp backend/pi-admin.mjs "$target/"
