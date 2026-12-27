#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
cd "$(dirname "$0")/.."
cargo build --release --locked --manifest-path backend/Cargo.toml --target-dir backend/target
