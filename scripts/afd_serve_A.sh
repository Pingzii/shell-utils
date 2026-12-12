#!/usr/bin/env bash
# 用途：启动 AFD Attention 角色；默认卡 0,1,2,3，API 端口 18000。
# 默认上下文：18K（18432 tokens）；用 MAX_MODEL_LEN 环境变量可显式覆盖。
# 执行位置：已安装 AFD 推理栈的 Ascend 容器内；以下命令从仓库根目录执行。
# 使用示例（先在另一个终端启动 afd_serve_F.sh，且两端配置匹配）：
#   bash scripts/afd_serve_A.sh
#   bash scripts/afd_serve_A.sh --enforce-eager
#   DBO=1 QUANT_MODE=4 GATE_ON_ATTENTION=false bash scripts/afd_serve_A.sh
# 前提：模型目录可读、4 张默认 Attention 卡可用；MODEL_PATH 可覆盖默认权重路径。
# 输出：前台 vllm 服务及日志；下方保留全部开关和 A/F 配套示例。
#
# AFD Attention role -- DeepSeek-V4-Flash, matrix-reproducible variant.
# All knobs come from the environment so one file covers every arm:
#   GATE_ON_ATTENTION=true|false   routing side       (perf table: FFN / Attention)
#   QUANT_MODE=0|4                 A2E transport      (0 = BF16, 4 = MXFP8)
#   DBO=0|1                        Dual Batch Overlap (1 -> adds the 4 DBO flags)
#   DBO_DEC=32 DBO_PRE=512         DBO thresholds     (only used when DBO=1)
#   ATTN_DEVICES=0,1,2,3  ATTN_RANKS=4  FFN_RANKS=4

# ============================================================================
# 用法示例（从 shell-utils 仓库根目录执行）
# 先在一个终端启动 F，再在另一个终端启动 A；下面每组都是两端配套命令。
# 两端的 GATE_ON_ATTENTION、QUANT_MODE、DBO、DBO_DEC、DBO_PRE、执行模式应保持一致。
# 默认：DBO=0，ENFORCE_EAGER=0（图模式），QUANT_MODE=0，GATE_ON_ATTENTION=false。
#
# 1. 默认：关闭 DBO，开启图模式，BF16 传输，gate 在 FFN：
#    bash scripts/afd_serve_F.sh
#    bash scripts/afd_serve_A.sh
#
# 2. 开启 DBO（decode/prefill 阈值可选，默认 32/512）：
#    DBO=1 DBO_DEC=32 DBO_PRE=512 bash scripts/afd_serve_F.sh
#    DBO=1 DBO_DEC=32 DBO_PRE=512 bash scripts/afd_serve_A.sh
#    关闭 DBO：两端都设 DBO=0，DBO_DEC/DBO_PRE 此时不生效。
#
# 3. 关闭图模式，使用 eager（两种写法等价）：
#    bash scripts/afd_serve_F.sh --enforce-eager
#    bash scripts/afd_serve_A.sh --enforce-eager
#    或：
#    ENFORCE_EAGER=1 bash scripts/afd_serve_F.sh
#    ENFORCE_EAGER=1 bash scripts/afd_serve_A.sh
#    开启图模式：两端都设 ENFORCE_EAGER=0，且不要传 --enforce-eager。
#    图模式配置为 FULL_DECODE_ONLY；命令行 --enforce-eager 优先于环境变量。
#
# 4. 开启 MXFP8 A2E 传输量化：
#    QUANT_MODE=4 bash scripts/afd_serve_F.sh
#    QUANT_MODE=4 bash scripts/afd_serve_A.sh
#    关闭 MXFP8 传输量化、恢复 BF16：两端都设 QUANT_MODE=0。
#    注意：这里控制 AFD connector 的传输量化，不是模型权重量化，
#    也不改变 KV_CACHE_DTYPE（默认 fp8）。
#
# 5. 关闭 gate_on_attention，将 gate 计算放到 FFN：
#    GATE_ON_ATTENTION=false bash scripts/afd_serve_F.sh
#    GATE_ON_ATTENTION=false bash scripts/afd_serve_A.sh
#    开启 gate_on_attention、放回 Attention：两端都设 GATE_ON_ATTENTION=true。
#    此变量使用 true/false，不使用 1/0。
#
# 6. 组合：DBO 开 + 图模式开 + MXFP8 传输 + gate 在 FFN：
#    DBO=1 ENFORCE_EAGER=0 QUANT_MODE=4 GATE_ON_ATTENTION=false bash scripts/afd_serve_F.sh
#    DBO=1 ENFORCE_EAGER=0 QUANT_MODE=4 GATE_ON_ATTENTION=false bash scripts/afd_serve_A.sh
#
# 7. 组合：DBO 关 + eager + BF16 传输 + gate 在 Attention：
#    DBO=0 QUANT_MODE=0 GATE_ON_ATTENTION=true bash scripts/afd_serve_F.sh --enforce-eager
#    DBO=0 QUANT_MODE=0 GATE_ON_ATTENTION=true bash scripts/afd_serve_A.sh --enforce-eager
#
# 上述 VAR=value 只作用于该次命令；若终端中已 export 其他配置，
# 请显式设置需要比较的全部开关，避免沿用旧值。
# ============================================================================
set -euo pipefail

# 默认使用图模式；传入 --enforce-eager 或 ENFORCE_EAGER=1 选择 eager。
ENFORCE_EAGER="${ENFORCE_EAGER:-0}"
while (( $# )); do
    case "$1" in
        --enforce-eager) ENFORCE_EAGER=1 ;;
        -h|--help)
            echo "用法：bash ${0##*/} [--enforce-eager]"
            echo "默认图模式；也可设置 ENFORCE_EAGER=1。A/F 两端使用相同模式。"
            exit 0 ;;
        *) echo "[ERROR] 未知参数：$1" >&2; exit 2 ;;
    esac
    shift
done
case "$ENFORCE_EAGER" in
    0) EXECUTION_ARGS=(--compilation-config "{\"cudagraph_capture_sizes\":${CUDAGRAPH_CAPTURE_SIZES:-[8,16,32,64,128]},\"cudagraph_mode\":\"FULL_DECODE_ONLY\"}") ;;
    1) EXECUTION_ARGS=(--enforce-eager) ;;
    *) echo '[ERROR] ENFORCE_EAGER 只能是 0 或 1。' >&2; exit 2 ;;
esac

MODEL_PATH="${MODEL_PATH:-/mnt/share/weight/DeepSeek-V4-Flash}"
SERVED_MODEL_NAME="${SERVED_MODEL_NAME:-DeepSeek-V4-Flash}"
ATTN_DEVICES="${ATTN_DEVICES:-0,1,2,3}"
ATTN_PORT="${ATTN_PORT:-18000}"
AFD_HOST="${AFD_HOST:-127.0.0.1}"
AFD_PORT="${AFD_PORT:-6239}"
MAX_MODEL_LEN="${MAX_MODEL_LEN:-18432}"
MAX_NUM_SEQS="${MAX_NUM_SEQS:-128}"
ATTN_RANKS="${ATTN_RANKS:-4}"
FFN_RANKS="${FFN_RANKS:-4}"

GATE_ON_ATTENTION="${GATE_ON_ATTENTION:-false}"
QUANT_MODE="${QUANT_MODE:-0}"
DBO="${DBO:-0}"
DBO_DEC="${DBO_DEC:-32}"
DBO_PRE="${DBO_PRE:-512}"

MAX_NUM_BATCHED_TOKENS="${MAX_NUM_BATCHED_TOKENS:-3072}"
BLOCK_SIZE="${BLOCK_SIZE:-32}"
KV_CACHE_DTYPE="${KV_CACHE_DTYPE:-fp8}"
PREFIX_CACHING="${PREFIX_CACHING:-0}"
case "$PREFIX_CACHING" in
    0) CACHE_ARGS=(--no-enable-prefix-caching) ;;
    1) CACHE_ARGS=(--enable-prefix-caching) ;;
    *) echo 'PREFIX_CACHING must be 0 or 1' >&2; exit 2 ;;
esac
python3 "$(dirname -- "${BASH_SOURCE[0]}")/check_topology.py" --kind afd --model "$MODEL_PATH" \
    --role attention --devices "$ATTN_DEVICES" --attention-ranks "$ATTN_RANKS" --ffn-ranks "$FFN_RANKS"

export ASCEND_RT_VISIBLE_DEVICES="$ATTN_DEVICES"
export VLLM_PLUGINS="ascend,afd"
export PYTHONUNBUFFERED="1"
export VLLM_USE_V1=1
export HCCL_BUFFSIZE="${HCCL_BUFFSIZE:-2048}"
export PYTORCH_NPU_ALLOC_CONF="expandable_segments:False"

DBO_ARGS=()
if [[ "$DBO" == "1" ]]; then
    DBO_ARGS=(--enable-dbo --ubatch-size 2 \
              --dbo-decode-token-threshold "$DBO_DEC" \
              --dbo-prefill-token-threshold "$DBO_PRE")
fi

AFD_CONFIG="$(printf '{"afd":{"role":"%s","connector":"CAMP2pAFDConnector","host":"%s","port":%s,"num_attention_ranks":%s,"num_ffn_ranks":%s,"compute_gate_on_attention":%s,"connector_extra_config":{"quant_mode":%s}}}' \
    "attention" "$AFD_HOST" "$AFD_PORT" "$ATTN_RANKS" "$FFN_RANKS" "$GATE_ON_ATTENTION" "$QUANT_MODE")"

echo "attention role -> gate_on_attention=$GATE_ON_ATTENTION quant_mode=$QUANT_MODE dbo=$DBO($DBO_DEC/$DBO_PRE) ranks=${ATTN_RANKS}A${FFN_RANKS}F devices=$ATTN_DEVICES prefix_caching=$PREFIX_CACHING"
echo "additional-config: $AFD_CONFIG"

exec vllm serve "$MODEL_PATH" \
    --served-model-name "$SERVED_MODEL_NAME" \
    --data-parallel-size "$ATTN_RANKS" \
    --tensor-parallel-size 1 \
    --enable-expert-parallel \
    "${CACHE_ARGS[@]}" \
    --host "${API_HOST:-127.0.0.1}" \
    --port "$ATTN_PORT" \
    --max-model-len "$MAX_MODEL_LEN" \
    --max-num-seqs "$MAX_NUM_SEQS" \
    "${EXECUTION_ARGS[@]}" \
    ${DBO_ARGS[@]+"${DBO_ARGS[@]}"} \
    --trust-remote-code \
    --block-size "$BLOCK_SIZE" \
    --kv-cache-dtype "$KV_CACHE_DTYPE" \
    --max-num-batched-tokens "$MAX_NUM_BATCHED_TOKENS" \
    --attention-config '{"indexer_kv_dtype":"fp8"}' \
    --additional-config "$AFD_CONFIG"
