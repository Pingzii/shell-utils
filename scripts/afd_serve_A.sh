#!/usr/bin/env bash
# AFD Attention role -- DeepSeek-V4-Flash, matrix-reproducible variant.
# All knobs come from the environment so one file covers every arm:
#   GATE_ON_ATTENTION=true|false   routing side       (perf table: FFN / Attention)
#   QUANT_MODE=0|4                 A2E transport      (0 = BF16, 4 = MXFP8)
#   DBO=0|1                        Dual Batch Overlap (1 -> adds the 4 DBO flags)
#   DBO_DEC=32 DBO_PRE=512         DBO thresholds     (only used when DBO=1)
#   ATTN_DEVICES=0,1,2,3  ATTN_RANKS=4  FFN_RANKS=4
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
    0) EXECUTION_ARGS=(--compilation-config '{"cudagraph_capture_sizes":[8,16,32,64,128],"cudagraph_mode":"FULL_DECODE_ONLY"}') ;;
    1) EXECUTION_ARGS=(--enforce-eager) ;;
    *) echo '[ERROR] ENFORCE_EAGER 只能是 0 或 1。' >&2; exit 2 ;;
esac

MODEL_PATH="${MODEL_PATH:-/mnt/share/weight/DeepSeek-V4-Flash}"
SERVED_MODEL_NAME="${SERVED_MODEL_NAME:-DeepSeek-V4-Flash}"
ATTN_DEVICES="${ATTN_DEVICES:-0,1,2,3}"
ATTN_PORT="${ATTN_PORT:-18000}"
AFD_HOST="${AFD_HOST:-127.0.0.1}"
AFD_PORT="${AFD_PORT:-6239}"
MAX_MODEL_LEN="${MAX_MODEL_LEN:-9216}"
MAX_NUM_SEQS="${MAX_NUM_SEQS:-128}"
ATTN_RANKS="${ATTN_RANKS:-4}"
FFN_RANKS="${FFN_RANKS:-4}"

GATE_ON_ATTENTION="${GATE_ON_ATTENTION:-true}"
QUANT_MODE="${QUANT_MODE:-0}"
DBO="${DBO:-0}"
DBO_DEC="${DBO_DEC:-32}"
DBO_PRE="${DBO_PRE:-512}"

MAX_NUM_BATCHED_TOKENS="${MAX_NUM_BATCHED_TOKENS:-3072}"
BLOCK_SIZE="${BLOCK_SIZE:-32}"
KV_CACHE_DTYPE="${KV_CACHE_DTYPE:-fp8}"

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

echo "attention role -> gate_on_attention=$GATE_ON_ATTENTION quant_mode=$QUANT_MODE dbo=$DBO($DBO_DEC/$DBO_PRE) ranks=${ATTN_RANKS}A${FFN_RANKS}F devices=$ATTN_DEVICES"
echo "additional-config: $AFD_CONFIG"

exec vllm serve "$MODEL_PATH" \
    --served-model-name "$SERVED_MODEL_NAME" \
    --data-parallel-size "$ATTN_RANKS" \
    --tensor-parallel-size 1 \
    --enable-expert-parallel \
    --host 127.0.0.1 \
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
