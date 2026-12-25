#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cargo build --release --locked --manifest-path backend/Cargo.toml --target-dir backend/target
