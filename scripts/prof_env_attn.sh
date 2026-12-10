#!/usr/bin/env bash
# Source before Attention launch: source scripts/prof_env_attn.sh RUN_NAME
# AFD_PROF_ROOT selects a shared absolute output root; no directories are created.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    echo 'Use source scripts/prof_env_attn.sh [RUN_NAME]' >&2
    exit 2
fi
source "$(dirname -- "${BASH_SOURCE[0]}")/prof_env.sh" attn "${1:-run_$(date +%Y%m%d_%H%M%S)}"
