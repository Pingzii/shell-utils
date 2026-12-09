#!/usr/bin/env bash
# 兼容旧入口；精度和性能统一由 aisbench_test.sh 实现。
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$SCRIPT_DIR/aisbench_test.sh" "$@"
