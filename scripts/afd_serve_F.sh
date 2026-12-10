#!/usr/bin/env bash
# AFD FFN role -- DeepSeek-V4-Flash, matrix-reproducible variant.
# Start THIS role first, then the attention role (8 s apart; the AFD connector
# waits only 1801 s for all clients to join).
# Same env knobs as afd_serve_A.sh; GATE_ON_ATTENTION and QUANT_MODE and
# the DBO thresholds MUST match the attention side.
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
FFN_DEVICES="${FFN_DEVICES:-4,5,6,7}"
FFN_PORT="${FFN_PORT:-18010}"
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

export ASCEND_RT_VISIBLE_DEVICES="$FFN_DEVICES"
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
    "ffn" "$AFD_HOST" "$AFD_PORT" "$ATTN_RANKS" "$FFN_RANKS" "$GATE_ON_ATTENTION" "$QUANT_MODE")"

echo "ffn role -> gate_on_attention=$GATE_ON_ATTENTION quant_mode=$QUANT_MODE dbo=$DBO($DBO_DEC/$DBO_PRE) ranks=${ATTN_RANKS}A${FFN_RANKS}F devices=$FFN_DEVICES"
echo "additional-config: $AFD_CONFIG"

exec vllm serve "$MODEL_PATH" \
    --served-model-name "$SERVED_MODEL_NAME" \
    --data-parallel-size "$FFN_RANKS" \
    --tensor-parallel-size 1 \
    --enable-expert-parallel \
    "${EXECUTION_ARGS[@]}" \
    ${DBO_ARGS[@]+"${DBO_ARGS[@]}"} \
    --block-size "$BLOCK_SIZE" \
    --host 127.0.0.1 \
    --port "$FFN_PORT" \
    --max-model-len "$MAX_MODEL_LEN" \
    --max-num-seqs "$MAX_NUM_SEQS" \
    --trust-remote-code \
    --kv-cache-dtype "$KV_CACHE_DTYPE" \
    --max-num-batched-tokens "$MAX_NUM_BATCHED_TOKENS" \
    --attention-config '{"indexer_kv_dtype":"fp8"}' \
    --additional-config "$AFD_CONFIG"
