#!/usr/bin/env bash
# Source before FFN launch: source scripts/prof_env_ffn.sh RUN_NAME
# Use the same RUN_NAME and AFD_PROF_ROOT as Attention, in its own launch shell.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    echo 'Use source scripts/prof_env_ffn.sh [RUN_NAME]' >&2
    exit 2
fi
source "$(dirname -- "${BASH_SOURCE[0]}")/prof_env.sh" ffn "${1:-run_$(date +%Y%m%d_%H%M%S)}"
