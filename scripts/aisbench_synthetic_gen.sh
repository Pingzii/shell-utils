#!/usr/bin/env bash
# 兼容旧 synthetic 入口，统一转发到 aisbench_test.sh perf。
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ $# -eq 7 && "$1" != --* && "$2" != --* && ! "$1" =~ ^[0-9]+$ ]]; then
    # 旧格式：模型路径 模型名 端口 输入长度 输出长度 并发数 请求数。
    exec bash "$SCRIPT_DIR/aisbench_test.sh" perf \
        --model-path "$1" --model "$2" --port "$3" \
        --input-len "$4" --output-len "$5" --concurrency "$6" --request-count "$7"
fi
exec bash "$SCRIPT_DIR/aisbench_test.sh" perf "$@"
