---
name: afd-performance
description: "Benchmark an AFD deployment after accuracy acceptance, preserving scenario workload, streaming semantics and profiler-free comparisons. Use for throughput, latency and concurrency sweeps."
---

# AFD 正式性能测试

## 输入、前置与独立使用
P6 或独立 benchmark；输入本次部署 fingerprint、已通过 P5 的证据、负载/并发/请求数、重复与热身策略、指标定义及 baseline。
读取 [公共契约](../afd-e2e/references/run-contract.md)。独立使用不等于绕过精度门禁；已有可信精度可经复核记录为本次 reused 前置证据。未知/失败则停止正式验收。

## 配置决策与执行
确认服务端两侧 profiler 全部关闭，不能只 unset 客户端环境。若必须重启已有服务，先取得停服授权；使用同构建和配置，另存进程身份。
从[场景配置](../../../docs/scenario-contract.md)选择性能后端和参数；全局并发由客户端控制，不能乘以 DP 再当请求并发。记录每 DP 的 max-num-seqs 与全局并发各自的值。
选择现有 `aisbench_run.sh` 时，核对其 `stream=False`、perf `ignore_eos=True`；以下命令仅属于该后端。场景提供其他 runner 时，读取其真实语法并保留同样的指标/证据约束。
该后端在改写配置前实际加载synthetic配置，提前暴露评测依赖问题。若报 `pkg_resources`，核对MMEngine与setuptools组合，在专用环境采用兼容版本或升级依赖；runner只给出错误，不自动降级包。精度可运行不能证明性能后端依赖完整。
```bash
cd "$SHELL_UTILS_ROOT"
set -o pipefail
# 每个并发点/重复使用新的 BENCH_DIR 和日志文件；顺序执行，不并行改共享配置。
AISBENCH_WORK_DIR="$BENCH_DIR" bash scripts/aisbench_run.sh perf \
  --host "$API_HOST" --port "$ATTN_PORT" --model "$SERVED_MODEL_NAME" \
  --model-path "$MODEL_PATH" --input-len "$INPUT_LEN" --output-len "$OUTPUT_LEN" \
  --request-count "$REQUEST_COUNT" --concurrency "$CONCURRENCY" \
  2>&1 | tee "$PERF_LOG"
```
所有变量来自 config，输入+输出与模板开销不能超过服务 context。保留 synthetic_config.py、生效 AISBench 模型配置、service_info.json、逐轮原始结果。
提前记录热身/重复策略，不事后挑选或删除慢点；对照采用同机同构建、交错运行，仅改变目标变量。按用户要求扫并发，串行改配置并保存每次快照。

## 指标与验收
提取 total/output token/s、成功/失败请求数、实际输入输出 tokens、E2EL 的 mean/p50/p90、运行起止时间和重复值。
非流式没有可验收的首 token 到达时间或 inter-token 到达序列；即使工具打印 TTFT/TPOT/ITL，也不能当流式指标。结果 JSON 用 `streaming=false`，这些指标置 null/不写。
如果用户明确要流式 TTFT/ITL，当前 wrapper 不支持：记录 Gap，按实际安装 AISBench CLI/配置审核 streaming 路径，不虚构 `--stream` 开关；不要偷偷修改共享配置再声称用了原 wrapper。
P6 通过须 `profiling_enabled=false`、零失败、正吞吐和有效结果证据。写入 `metrics.total_token_throughput/failed_requests/streaming`，再 record P6。多点结果都保留，摘要说明均值/中位数口径，不混用两者。

## 异常、授权与输出
perf 低于基线先查成功率、token 定义、负载、并发、版本/图命中与采样窗口，再触发 profiling；不能仅由吞吐推断 IO-bound 或算力瓶颈。
新配置/服务版本需要新 run 和适用的精度证据。共享 AISBench 配置不能同时写；恢复自己备份前核对没有其他人后续修改。停服务、占设备或安装包遵守授权边界。
报告含 workload、streaming、A/F TP/DP/EP/设备、gate/quant/DBO/图、版本、原始轮次、吞吐与时延定义、baseline 和百分比。
[场景与后端配置](../../../docs/scenario-contract.md)。
