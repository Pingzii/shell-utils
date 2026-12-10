#!/usr/bin/env bash
# Shared implementation; source prof_env_attn.sh / prof_env_ffn.sh instead.
# Sets environment only: no mkdir, NPU import, process or network operation.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    echo 'Source prof_env_attn.sh or prof_env_ffn.sh before launching the role.' >&2
    exit 2
fi

_afd_configure_profiler_env() {
    local side="${1:-}" run="${2:-run_$(date +%Y%m%d_%H%M%S)}"
    local here root prefix key value
    case "$side" in
        attn) prefix=AFD_NPU_ATTENTION_PROFILER ;;
        ffn) prefix=AFD_NPU_FFN_PROFILER ;;
        *) echo 'Profiler side must be attn or ffn' >&2; return 2 ;;
    esac
    if [[ ! "$run" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ || "$run" == . || "$run" == .. ]]; then
        echo 'Invalid profiler run name (one directory component required)' >&2
        return 2
    fi
    here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)" || return
    root="${AFD_PROF_ROOT:-${PROF_ROOT:-$here/runs/profiling}}"
    case "$root" in
        /*|[[:alpha:]]:/*) ;;
        *) echo 'AFD_PROF_ROOT must be an absolute path' >&2; return 2 ;;
    esac
    for key in SKIP_FIRST WAIT WARMUP ACTIVE REPEAT; do
        case "$key" in
            SKIP_FIRST) value="${PROF_SKIP_FIRST:-5}" ;;
            WAIT) value="${PROF_WAIT:-0}" ;;
            WARMUP) value="${PROF_WARMUP:-1}" ;;
            ACTIVE) value="${PROF_ACTIVE:-10}" ;;
            REPEAT) value="${PROF_REPEAT:-1}" ;;
        esac
        if [[ ! "$value" =~ ^(0|[1-9][0-9]{0,6})$ ]]; then
            echo "PROF_$key must be a bounded non-negative integer" >&2; return 2
        fi
        if [[ ( "$key" == ACTIVE || "$key" == REPEAT ) && "$value" == 0 ]]; then
            echo "PROF_$key must be positive" >&2; return 2
        fi
    done
    # Validate everything before changing the caller's profiler variables.
    export "${prefix}_ENABLE=1" "${prefix}_DIR=${root%/}/$run/$side"
    export "${prefix}_SKIP_FIRST=${PROF_SKIP_FIRST:-5}" "${prefix}_WAIT=${PROF_WAIT:-0}"
    export "${prefix}_WARMUP=${PROF_WARMUP:-1}" "${prefix}_ACTIVE=${PROF_ACTIVE:-10}"
    export "${prefix}_REPEAT=${PROF_REPEAT:-1}"
}

_afd_configure_profiler_env "$@"
