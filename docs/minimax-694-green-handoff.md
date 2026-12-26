# Green-zone handoff — MiniMax-M3 PR #694 A5 E2E qualification

Date: 2026-12-26
Blue owner: AFD team
Green owner: A5 service agent
Source PR: https://github.com/vllm-project/afd-plugin/pull/694

## 1. Goal

Run the five new MiniMax-M3 synchronous CAMP2P E2E cases on the current PR
revision and return device evidence. This is the remaining maintainer P1 for
PR #694; no code changes are requested from the green zone.

Do not edit code, lower AISBench 0-shot chat samples/thresholds, substitute 4A4F for 4-device
cases, or push/upload anything.

## Tooling and checkpoint

Use the skills under:

<https://github.com/Pingzii/shell-utils/tree/main/.agents/skills>

Recommended skill use for this run:

- `afd-e2e` for orchestration and stage/evidence discipline;
- `afd-container` for the existing container/resource check;
- `afd-build` to verify the pinned runtime/operator identity;
- `afd-serve` for role readiness/liveness and API checks;
- `afd-accuracy` for the separate AISBench 0-shot chat GSM8K gate.

**Important:** the skills' default launch scripts target DSV4 CAMP2P. Do not
run those scripts for this MiniMax job. The MiniMax-specific E2E commands below
take precedence; the skills supply the environment, authorization, evidence and
reporting rules.

MiniMax weights are under `/mnt/share/weight`. Locate the MiniMax-M3.1-Flash
directory there, verify `config.json` and its architecture (text vs VL), and
record the exact path and `config.json` hash. Set:

```bash
ls -la /mnt/share/weight | grep -i minimax
export AFD_NPU_E2E_MODEL=/mnt/share/weight/<actual-MiniMax-M3.1-Flash-directory>
```

Do not pick a checkpoint that cannot fit the selected layout; capacity failure
is a failed prerequisite, not permission to relabel an 8-device run as 2A2F.

## 2. Exact revision and runtime

```bash
cd /path/to/afd-plugin
git fetch https://github.com/vllm-project/afd-plugin.git pull/694/head:pr-694
git checkout pr-694
git reset --hard pr-694
git rev-parse HEAD
# expected: d74e308523dfa4f6e5b18bb3909e1f0c3d46d3e6
git status --short             # must be empty
```

Current PR head: `d74e3085` (docs recipe; runtime implementation `5fe77876`).
Pinned runtime:

- vLLM 0.34.0, commit `62d4bc3c7e33b1b6c906e233e6af2d3506c482ca`
- vLLM-Ascend `7dcdb690caf879a17ab07382880d5773f5202e20`
- Checkpoint: local MiniMax-M3.1-Flash, W4A4/MXFP4, text or VL, compatible
  with the selected layout
- Do not change stack pins or pass `--kv-cache-dtype`; keep native `auto` KV
  and record the effective dtype.

Read before running:

- `tests/e2e/README.md` → “MiniMax-M3 NPU cases”
- `docs/npu/MINIMAX_M3_AFD_TEST_CHECKLIST.md` → execution contract
- `recipe/npu/CAMP2pAFDConnector/minimax_m3_flash/README.md` → TP1 4A4F launch
  reference (E2E harness starts the services; do not also start the recipe)

## 3. Workload

Five manual E2E cases, all synchronous CAMP2P, FFN-side routing, mode 0, DBO
off, EP on both roles:

| Case | Devices | Acceptance |
| --- | ---: | --- |
| `baseline-minimax-m3-eager-4` | 4 | native control; 4 concurrent non-empty chat; strict cleanup |
| `afd-minimax-m3-sync-camp2p-eager-2a2f` | 4 | same |
| `afd-minimax-m3-sync-camp2p-graph-2a2f` | 4 | same + graph replay from Attention and FFN |
| `afd-minimax-m3-sync-camp2p-eager-4a4f` | 8 | same; keep separate from 2A2F |
| `afd-minimax-m3-sync-camp2p-graph-4a4f` | 8 | same + replay both roles |

These E2E cases are **lifecycle/chat-liveness only**; they do not run GSM8K.
MiniMax accuracy is measured separately with AISBench 0-shot chat
(`vllm_api_general_chat` + 0-shot CoT chat prompt, GSM8K-100, threshold 0.90).
The current-revision native auto-KV 0-shot chat result is 96.00.
Text-only checkpoints omit `--language-model-only`; VL checkpoints must use it
(the case detects the architecture automatically).

## 4. Commands

Run from the repository root, sequentially. Do not run all five with one
device-count setting.

### 4.1 4-device cases

```bash
export AFD_E2E_BACKEND=npu
export AFD_NPU_E2E_MODEL=/actual/path/to/MiniMax-M3.1-Flash
export AFD_E2E_DEVICES=0,1,2,3

EVID=/path/to/runs/minimax-694-$(date +%Y%m%d_%H%M%S)-4dev
mkdir -p "$EVID"

python -m pytest -q -s \
  "tests/e2e/models/minimax_m3/test_sync_camp2p_npu.py::test_minimax_m3_sync_camp2p[baseline-minimax-m3-eager-4]" \
  --basetemp="$EVID" 2>&1 | tee "$EVID/baseline.log"

python -m pytest -q -s \
  "tests/e2e/models/minimax_m3/test_sync_camp2p_npu.py::test_minimax_m3_sync_camp2p[afd-minimax-m3-sync-camp2p-eager-2a2f]" \
  --basetemp="$EVID" 2>&1 | tee "$EVID/2a2f-eager.log"

python -m pytest -q -s \
  "tests/e2e/models/minimax_m3/test_sync_camp2p_npu.py::test_minimax_m3_sync_camp2p[afd-minimax-m3-sync-camp2p-graph-2a2f]" \
  --basetemp="$EVID" 2>&1 | tee "$EVID/2a2f-graph.log"
```

### 4.2 8-device cases

```bash
export AFD_E2E_DEVICES=0,1,2,3,4,5,6,7
EVID8=/path/to/runs/minimax-694-$(date +%Y%m%d_%H%M%S)-8dev
mkdir -p "$EVID8"

python -m pytest -q -s \
  "tests/e2e/models/minimax_m3/test_sync_camp2p_npu.py::test_minimax_m3_sync_camp2p[afd-minimax-m3-sync-camp2p-eager-4a4f]" \
  --basetemp="$EVID8" 2>&1 | tee "$EVID8/4a4f-eager.log"

python -m pytest -q -s \
  "tests/e2e/models/minimax_m3/test_sync_camp2p_npu.py::test_minimax_m3_sync_camp2p[afd-minimax-m3-sync-camp2p-graph-4a4f]" \
  --basetemp="$EVID8" 2>&1 | tee "$EVID8/4a4f-graph.log"
```

If 2A2F reports capacity failure, stop and report it; do not substitute 4A4F for
a 4-device result. 4A4F can still be run separately.

## 5. Evidence to return

For each case:

- `run.json` (from `--basetemp` run directory): `configuration.classification`,
  `acceptance_passed`, `shutdown.status`, `cleanup.status`, effective commands;
- `pytest.log`/tee log; A/F role logs (`attention.log`, `ffn.log` if present);
- E2E chat liveness: number of non-empty responses and any error records;
- for the separate AISBench 0-shot chat accuracy run: result, accuracy, sample
  count and configuration snapshot;
- graph cases: `AFD E2E execution ... graph_replays=...` lines from both roles,
  and `mrv2.json` if generated;
- effective KV dtype from logs;
- actual runtime and checkpoint identity:

```bash
python - <<'PY'
import vllm, vllm_ascend
print("vllm", getattr(vllm, "__version__", "unknown"))
print("vllm_ascend", getattr(vllm_ascend, "__version__", "unknown"))
PY
git rev-parse HEAD
sha256sum "$AFD_NPU_E2E_MODEL/config.json"
```

Report table:

```text
case | device count | source SHA | AISBench 0-shot chat accuracy | graph replay A/F | shutdown | cleanup | result | evidence path
```

Do not summarize a failed run as passed. On the first failure, stop (at most
one retry with evidence), keep logs, and report the exact command and traceback
tail. Green must not push or upload; return evidence paths/conclusions through
the user.

## 6. Known constraints / pitfalls

- Do not add `--kv-cache-dtype fp8`; the current E2E uses native `auto`.
- Do not add `--enable-dbo` or `--ubatch-size`; MiniMax rejects both.
- The recipe and E2E use TP1; the old runbook’s TP2 commands are diagnostics
  only and are not this qualification run.
- The historical 12-03 A5 result used FP8 KV and predates the current FFN
  allocation/ownership changes; it cannot be cited as this revision’s evidence.
- Stop native control fully before starting AFD; a stale listener must fail
  preflight. Use the managed `run_case_entry` cleanup, not ad-hoc killing.
- Note: current head `d74e3085` is docs-only over runtime `5fe77876`; record
  both in the report.
