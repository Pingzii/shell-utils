#!/usr/bin/env bash
# AFD Attention role -- DeepSeek-V4.1-Flash on Ascend A5 (single host, 4A4F).
# Attention DP4/TP1 on devices 0-3; start afd_serve_F.sh first.
#
# Defaults target the official / MXFP checkpoint at
# /mnt/share/weight/DeepSeek-V4.1-Flash. Override any value via the environment.
set -euo pipefail

MODEL_PATH="${MODEL_PATH:-/mnt/share/weight/DeepSeek-V4.1-Flash}"
SERVED_MODEL_NAME="${SERVED_MODEL_NAME:-DeepSeek-V4.1-Flash}"

# ---- AFD topology (4A4F) ----
ATTN_DEVICES="${ATTN_DEVICES:-0,1,2,3}"
ATTN_PORT="${ATTN_PORT:-18000}"
AFD_HOST="${AFD_HOST:-127.0.0.1}"
AFD_PORT="${AFD_PORT:-6239}"
ATTN_RANKS="${ATTN_RANKS:-4}"
FFN_RANKS="${FFN_RANKS:-4}"

# ---- runtime knobs ----
MAX_MODEL_LEN="${MAX_MODEL_LEN:-9216}"
MAX_NUM_SEQS="${MAX_NUM_SEQS:-64}"
MAX_NUM_BATCHED_TOKENS="${MAX_NUM_BATCHED_TOKENS:-3072}"
BLOCK_SIZE="${BLOCK_SIZE:-128}"
EAGER="${EAGER:-1}"
QUANT_MODE="${QUANT_MODE:-0}"

# V4.1 needs --no-swa-bounded-replay: AFD keeps decoder replay eagerly.
# Quantization: modelslim checkpoints ship quant_model_description.json.
if [[ -z "${QUANTIZATION-}" ]]; then
    if [[ -f "$MODEL_PATH/quant_model_description.json" ]]; then
        QUANTIZATION="ascend"
    elif grep -q "deepseek_v4_fp8" "$MODEL_PATH/config.json" 2>/dev/null; then
        QUANTIZATION="deepseek_v4_fp8"
    else
        QUANTIZATION="deepseek_v4_fp8"
    fi
fi

QUANT_ARGS=()
if [[ -n "$QUANTIZATION" ]]; then
    QUANT_ARGS+=(--quantization "$QUANTIZATION")
fi

# Engram is optional in the runtime: `_engram_enabled_for_runtime` requires an
# explicit --engram-config. AFD bring-up disables it by default; set
# ENABLE_ENGRAM=1 to enable it for the official checkpoint.
ENGRAM_ARGS=()
if [[ -z "${ENGRAM_CONFIG-}" && "${ENABLE_ENGRAM:-0}" == "1" ]] && grep -q 'engram' "$MODEL_PATH/config.json" 2>/dev/null; then
    ENGRAM_CONFIG='{"cpu_offload":true,"dp_shared_memory":true}'
fi
if [[ -n "${ENGRAM_CONFIG-}" ]]; then
    ENGRAM_ARGS+=(--engram-config "$ENGRAM_CONFIG")
fi

# The AFD adapter supports text-only execution; enable it for VL checkpoints.
if [[ -z "${LANGUAGE_MODEL_ONLY-}" ]]; then
    if grep -q '"vision_config"' "$MODEL_PATH/config.json" 2>/dev/null; then
        LANGUAGE_MODEL_ONLY=1
    else
        LANGUAGE_MODEL_ONLY=0
    fi
fi
LANGUAGE_ARGS=()
if [[ "$LANGUAGE_MODEL_ONLY" == "1" ]]; then
    LANGUAGE_ARGS+=(--language-model-only)
fi

export ASCEND_RT_VISIBLE_DEVICES="$ATTN_DEVICES"
export VLLM_PLUGINS="ascend,afd"
export PYTHONUNBUFFERED="1"
export VLLM_USE_V1=1
export HCCL_BUFFSIZE="${HCCL_BUFFSIZE:-1600}"
export PYTORCH_NPU_ALLOC_CONF="${PYTORCH_NPU_ALLOC_CONF:-expandable_segments:True}"
export HCCL_CONNECT_TIMEOUT="${HCCL_CONNECT_TIMEOUT:-1200}"
export HCCL_EXEC_TIMEOUT="${HCCL_EXEC_TIMEOUT:-2040}"
export VLLM_EXECUTE_MODEL_TIMEOUT_SECONDS="${VLLM_EXECUTE_MODEL_TIMEOUT_SECONDS:-3000}"
export OMP_PROC_BIND="${OMP_PROC_BIND:-false}"
export OMP_NUM_THREADS="${OMP_NUM_THREADS:-10}"

AFD_CONFIG="$(printf '{"afd":{"role":"%s","connector":"CAMP2pAFDConnector","host":"%s","port":%s,"num_attention_ranks":%s,"num_ffn_ranks":%s,"compute_gate_on_attention":false,"connector_extra_config":{"quant_mode":%s}}}' \
    "attention" "$AFD_HOST" "$AFD_PORT" "$ATTN_RANKS" "$FFN_RANKS" "$QUANT_MODE")"

GRAPH_ARGS=()
if [[ "$EAGER" == "1" ]]; then
    GRAPH_ARGS+=(--enforce-eager)
else
    GRAPH_ARGS+=(--compilation-config '{"cudagraph_mode":"FULL_DECODE_ONLY"}')
fi

echo "attention role -> model=$SERVED_MODEL_NAME quant=$QUANTIZATION quant_mode=$QUANT_MODE block=$BLOCK_SIZE eager=$EAGER"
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
    --max-num-batched-tokens "$MAX_NUM_BATCHED_TOKENS" \
    --gpu-memory-utilization "${GPU_MEMORY_UTILIZATION:-0.90}" \
    --block-size "$BLOCK_SIZE" \
    --tokenizer-mode deepseek_v41 \
    --reasoning-parser deepseek_v41 \
    --no-swa-bounded-replay \
    --trust-remote-code \
    "${QUANT_ARGS[@]}" \
    "${ENGRAM_ARGS[@]}" \
    "${LANGUAGE_ARGS[@]}" \
    "${GRAPH_ARGS[@]}" \
    --additional-config "$AFD_CONFIG"
