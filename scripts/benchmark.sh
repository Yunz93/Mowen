#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Run after building the backend. No live model or credentials required.
set -euo pipefail
cd "$(dirname "$0")/.."
export MOWEN_SOAK_SECONDS="${MOWEN_SOAK_SECONDS:-60}"
if ! [[ "$MOWEN_SOAK_SECONDS" =~ ^[1-9][0-9]*$ ]]; then
  echo '请设置正整数秒数 MOWEN_SOAK_SECONDS。' >&2
  exit 2
fi
cargo test --release --locked --manifest-path backend/Cargo.toml tests::endurance -- --nocapture --test-threads=1
swift test --filter HistoryBenchmarkTests
