---
name: afd-performance
description: "Benchmark AFD or a native baseline after accuracy acceptance, using streaming performance requests and frozen workload/topology profiles. Use for throughput, TPOT and concurrency sweeps."
---

# AFD 正式性能测试

## 输入、前置与独立使用
P6 或独立 benchmark；输入本次部署 fingerprint、已通过 P5 的证据、负载/并发/请求数、重复与热身策略、指标定义及 baseline。
读取 [公共契约](../afd-e2e/references/run-contract.md)。独立使用不等于绕过精度门禁；已有可信精度可经复核记录为本次 reused 前置证据。未知/失败则停止正式验收。

## 配置决策与执行
确认服务端两侧 profiler 全部关闭，不能只 unset 客户端环境。若必须重启已有服务，先取得停服授权；使用同构建和配置，另存进程身份。
从[场景配置](../../../docs/scenario-contract.md)选择性能后端和参数；全局并发由客户端控制，不能乘以 DP 再当请求并发。记录每 DP 的 max-num-seqs 与全局并发各自的值。
使用perf_matrix.py时先确认容器内`ss -ltnpH`可执行；该工具用于当前API监听归属核验。缺少运行/诊断依赖时按已有授权补齐并记录安装变化，具体包名及兼容处理按[问题库](../../../knowledge-base/README.md)检索。
使用现有 AISBench 后端时，性能选择 `vllm_api_stream_chat.py`（`stream=True`），精度仍选择独立的 `vllm_api_general_chat.py`。文件路径与 `--models` 必须一致；perf 设置本轮输出长度、全局并发、请求数、`ignore_eos=True`、`request_rate=0`。场景使用其他后端时，先核对其真实接口。
负载、配置映射、上下文、缓存、服务身份与矩阵产物统一按[性能协议](../../../docs/performance-protocol.md)执行。模型、容器、版本和拓扑实际值仅保存在选定场景；该文档不授予设备或停服权限。
```bash
cd "$SHELL_UTILS_ROOT"
set -o pipefail
# 每个并发点/重复使用新的 BENCH_DIR 和日志文件；顺序执行，不并行改共享配置。
AISBENCH_WORK_DIR="$BENCH_DIR" bash scripts/aisbench_run.sh perf \
  --host "$API_HOST" --port "$ATTN_PORT" --model "$SERVED_MODEL_NAME" \
  --model-path "$MODEL_PATH" --input-len "$INPUT_LEN" --output-len "$OUTPUT_LEN" \
  --request-count "$REQUEST_COUNT" --concurrency "$CONCURRENCY" --context-limit "$MAX_MODEL_LEN" \
  2>&1 | tee "$PERF_LOG"
```
所有变量来自场景：ISL写synthetic的MinValue/MaxValue，OSL写max_out_len；并发不是请求数，也不是每DP的物理batch。名义ISL+OSL须预留context余量，实际token总数不得超过服务上限。此类synthetic对比双方关闭prefix caching，记录实际InputTokens和OutputTokens。保留synthetic/model配置、benchmark-config.json、service_info.json和原始结果。
提前记录热身/重复策略，不事后挑选或删除慢点；对照采用同机同构建、交错运行，仅改变目标变量。按用户要求扫并发，串行改配置并保存每次快照。
矩阵实验可用 `scripts/perf_matrix.py plan/serve/run/summary`：先检查计划，只对已预约并核对身份的本地服务运行；按等卡数、同负载、同并发配对。容量估计和排队标记保留，OOM/失败/未运行点不补零。脚本边界及命令见性能协议。

## 指标与验收
提取total/output token/s、完整成功/失败计数、实际tokens及TTFT/TPOT/E2EL的mean/p50/p90；按被测AISBench版本确认原始CSV单位，不把秒当毫秒。`scripts/read_aisbench_perf.py`解析原生成对CSV/JSON，格式或阶段不符则停止。
用 `scripts/check_stream.py`先核对同服务的SSE与分时到达的内容chunk；正的TTFT/TPOT本身不证明流式，chunk也不等于token。服务PID/端口归属和本轮POST日志必须对应；未取得有效流式证据不能通过延迟验收。历史非流式结果的TTFT/TPOT/ITL置null，不追认成流式数据。
P6通过须 `profiling_enabled=false`、零失败、完整请求和正吞吐。流式记录 `checks.streaming_observed=true`、`metrics.streaming=true`、正的`ttft_ms/tpot_ms`及`request_count/success_requests`，并附原始证据。多点结果都保留，摘要说明均值/中位数口径；新后端没有采到的指标不补造。

## 异常、授权与输出
遇错或结果异常先查[问题库](../../../knowledge-base/README.md)，按公共契约保存证据、复验并回写；需要机制证据时进入P7。
新配置/服务版本需要新 run 和适用的精度证据。共享 AISBench 配置不能同时写；恢复自己备份前核对没有其他人后续修改。停服务、占设备或安装包遵守授权边界。
报告含 workload、streaming、A/F TP/DP/EP/设备、gate/quant/DBO/图、版本、原始轮次、吞吐与时延定义、baseline 和百分比。
[场景与后端配置](../../../docs/scenario-contract.md)。
