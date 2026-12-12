#!/usr/bin/env bash
# Launch one native Ascend MoE service for the selected TP1/uniform-EP scenario.
# MODEL_PATH and SERVED_MODEL_NAME must come from the same benchmark profile as AFD.
# Example (after checking allocation): MIX_DEVICES=0,1,2,3 bash scripts/mix_serve.sh
# This starts a foreground service; it does not stop another process or reserve cards.
set -euo pipefail
if (( $# )); then echo 'Configure this launcher through the selected profile/environment; no positional arguments.' >&2; exit 2; fi
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
: "${MODEL_PATH:?Set MODEL_PATH from the selected benchmark profile}"
: "${SERVED_MODEL_NAME:?Set SERVED_MODEL_NAME from the selected benchmark profile}"
MIX_DEVICES="${MIX_DEVICES:-0,1,2,3}"
IFS=',' read -r -a DEVICES <<< "$MIX_DEVICES"
DP="${#DEVICES[@]}"
python3 "$SCRIPT_DIR/check_topology.py" --kind mix --model "$MODEL_PATH" --devices "$MIX_DEVICES"
PREFIX_CACHING="${PREFIX_CACHING:-0}"
case "$PREFIX_CACHING" in
    0) CACHE_ARGS=(--no-enable-prefix-caching) ;;
    1) CACHE_ARGS=(--enable-prefix-caching) ;;
    *) echo 'PREFIX_CACHING must be 0 or 1' >&2; exit 2 ;;
esac
case "${ENFORCE_EAGER:-0}" in
    0) GRAPH_ARGS=(--compilation-config "{\"cudagraph_capture_sizes\":${CUDAGRAPH_CAPTURE_SIZES:-[8,16,32,64,128,256]},\"cudagraph_mode\":\"FULL_DECODE_ONLY\"}") ;;
    1) GRAPH_ARGS=(--enforce-eager) ;;
    *) echo 'ENFORCE_EAGER must be 0 or 1' >&2; exit 2 ;;
esac
export ASCEND_RT_VISIBLE_DEVICES="$MIX_DEVICES"
# VLLM_PLUGINS filters entry-point names in both platform and general groups.
# The platform alone does not register native Ascend model implementations.
export VLLM_PLUGINS="ascend,ascend_model,ascend_kv_connector,ascend_service_profiling"
export PYTHONUNBUFFERED=1
export VLLM_USE_V1=1
export PYTORCH_NPU_ALLOC_CONF="expandable_segments:False"
export HCCL_BUFFSIZE="${HCCL_BUFFSIZE:-2048}"
echo "native mixed deployment: devices=$MIX_DEVICES dp=$DP tp=1 prefix_caching=$PREFIX_CACHING"
exec vllm serve "$MODEL_PATH" \
    --served-model-name "$SERVED_MODEL_NAME" \
    --data-parallel-size "$DP" --tensor-parallel-size 1 --enable-expert-parallel \
    --host "${API_HOST:-127.0.0.1}" --port "${API_PORT:-18000}" \
    --max-model-len "${MAX_MODEL_LEN:-20480}" \
    --max-num-seqs "${MAX_NUM_SEQS:-256}" \
    --max-num-batched-tokens "${MAX_NUM_BATCHED_TOKENS:-3072}" \
    --block-size "${BLOCK_SIZE:-32}" --kv-cache-dtype "${KV_CACHE_DTYPE:-fp8}" \
    --attention-config '{"indexer_kv_dtype":"fp8"}' \
    "${CACHE_ARGS[@]}" "${GRAPH_ARGS[@]}" --trust-remote-code
