#!/usr/bin/env bash
# Launch ONE owned AFD role with the existing plugin profiler enabled.
# bash scripts/afd_prof_run.sh ffn RUN_NAME --serve-script FILE [--print] [-- SERVE_ARGS...]
# Start FFN then Attention in separate terminals, with the same run name/root.
# --print is side-effect free. Real launch needs the same resource authorization as serve.
set -euo pipefail
usage() {
    echo 'Usage: afd_prof_run.sh attn|ffn RUN_NAME --serve-script FILE [--print] [-- SERVE_ARGS...]'
}
if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then usage; exit 0; fi
if (( $# < 2 )); then usage >&2; exit 2; fi
case "$1" in
    attn|attention|a) side=attn; prefix=AFD_NPU_ATTENTION_PROFILER ;;
    ffn|f) side=ffn; prefix=AFD_NPU_FFN_PROFILER ;;
    *) usage >&2; exit 2 ;;
esac
run="$2"
shift 2
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
serve=''
print_only=0
while (( $# )); do
    case "$1" in
        --print) print_only=1; shift ;;
        --serve-script)
            if (( $# < 2 )) || [[ -z "$2" || "$2" == --* ]]; then usage >&2; exit 2; fi
            serve="$2"; shift 2 ;;
        --) shift; break ;;
        *) usage >&2; exit 2 ;;
    esac
done
[[ -n "$serve" ]] || { echo 'Explicit --serve-script is required; select it from the scenario.' >&2; exit 2; }
[[ -f "$serve" ]] || { echo "Serve script not found: $serve" >&2; exit 2; }
source "$here/prof_env.sh" "$side" "$run"
dir_var="${prefix}_DIR"
trace_dir="${!dir_var}"
printf 'Role=%s run=%s trace_dir=%s\n' "$side" "$run" "$trace_dir"
for suffix in ENABLE DIR SKIP_FIRST WAIT WARMUP ACTIVE REPEAT; do
    key="${prefix}_$suffix"
    printf '%s=%s\n' "$key" "${!key}"
done
printf 'exec: bash %q (%d serve arguments; values are not logged)\n' "$serve" "$#"
if (( print_only )); then exit 0; fi
# New role directory only. Never mix another collection into an existing side.
mkdir -p -- "$(dirname -- "$trace_dir")"
mkdir -- "$trace_dir" || { echo 'Choose a new run name; role output already exists.' >&2; exit 2; }
exec bash "$serve" "$@"
