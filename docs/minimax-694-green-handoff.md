# MiniMax #694 — current evidence and execution scope

## User decision

- Reuse the completed A5 4A4F report; no separate 4A4F eager/graph run is
  scheduled for this round.
- 2A2F eager already failed while loading FFN W4A4 experts. Do not schedule
  2A2F graph on this checkpoint: the same weight-loading capacity limit is
  established by the routed-weight lower bound below. Graph itself was not run.
- Keep E2E case definitions in source. This update changes the reporting and
  execution plan, not the implemented configurations or test results.

## Evidence to retain

| Configuration | Result | Source |
| --- | --- | --- |
| A5 4A4F eager/graph | Completions HTTP 200, graph replay observed, graph GSM8K 94.39% | 2026-12-03, 2f0b0271 |
| A5 4A4F graph performance | 256781 total token/s, 978 output token/s, E2EL 3757.4ms, zero failures | Same original build; 128 requests/concurrency, input8192/output32, FP8 KV |
| Native auto-KV control | AISBench 0-shot GSM8K-100 96.00%; SIGTERM/strict-cleanup failure remains recorded | Latest auto-KV report |
| 2A2F eager | FFN expert-loading OOM | Latest auto-KV report |
| 2A2F graph | Same 96.1875 GiB/rank weight requirement exceeds capacity; not executed | Capacity calculation plus eager OOM |

Original 4A4F report:
https://github.com/vllm-project/afd-plugin/pull/694#issuecomment-7384112728

PR head remains ebe4992dccbfb666317d5d16e94b91fa2168602f. The old 4A4F
measurement retains its original date/build; it is not relabeled as a new-head
run. The native cleanup failure is not converted into a lifecycle pass.

The PR now uses one A5 results table and no longer lists 4A4F as a new pending
measurement. The previous five-case execution plan is archived in
GREEN_HANDOFF-five-case-plan-superseded.md and is not an active run request.
No new device experiment is requested by this handoff update. Preserve existing
local logs; green does not push/upload. Any follow-up execution scope is to be
set separately by the user.

## Quantified capacity evidence (user report, 2026-12-26)

- Config: 60 layers = 57 MoE + 3 dense; 128 experts/layer; hidden6144,
  intermediate3072. EP2 loads64 experts per F rank, packed4-bit weights.
- w13:1.125 GiB/layer/rank; w2:0.5625 GiB/layer/rank.
- 57 layers require96.1875 GiB/F rank,192.375 GiB/two F ranks, before scales,
  shared/dense weights or runtime buffers.
- PyTorch-reported capacity91.75 GiB/device gives183.5 GiB/two F devices,
  shortfall8.875 GiB. Even2x96 GiB physical memory is less than192.375 GiB.
- Observed expert-load OOM:85.82 GiB allocated,0.78 GiB free,1.12 GiB request.
- EP4 reduces the routed-weight lower bound to48.09375 GiB/F rank, consistent
  with the completed native control and historical4A4F run.
- The user-reported126 device check found the same96 GiB-class Ascend950DT;
  moving hosts or waiting for idle cards cannot change the2-F-rank bound.
  Blue did not independently inspect the126 machine or its logs.
- Arithmetic verification:2a2f-capacity-verified.json. Green report artifacts
  reported by the user:2a2f-capacity-math.txt,126-check-20261226.md,REPORT.md
  under/home/s00988495/runs/minimax-694-20261226_1255-4dev-2a2f/.
