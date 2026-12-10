---
name: afd-profiling
description: "Collect AFD Attention/FFN profiles or analyze existing trace/kernel CSVs. Use for per-rank operator summaries, baseline comparisons and evidence-based bottleneck investigation."
---

# AFD Profiling 与归因

## 场景、输入与前置
用户要求分析或 P6 异常时进入 P7；输入已保存的 profiler-off 性能、具体假设、目标构建、A/F PID/设备映射、profiling 配置、请求负载及时间窗口。
读 [公共契约](../afd-e2e/references/run-contract.md)、[排障参考](../afd-e2e/references/troubleshooting.md)。没有真实 trace，结论只能是候选假设。

## 两种采集路径与真实命令
先读 [采集/解析指南](../../../docs/profiling.md)，按目标区分 AFD 的按 step schedule 与原生 vLLM 的 HTTP 控制。核对实际安装版本，不在同一 worker 同时开启两套 profiler。

AFD 使用已有 plugin 实现，新增 wrapper 负责导出角色环境和启动，不替用户停止旧服务：
```bash
cd "$SHELL_UTILS_ROOT"
# 两个终端使用相同 PROFILE_RUN / AFD_PROF_ROOT；先 F 后 A。
bash scripts/afd_prof_run.sh ffn "$PROFILE_RUN" --serve-script "$FFN_SERVE_SCRIPT" --print
bash scripts/afd_prof_run.sh ffn "$PROFILE_RUN" --serve-script "$FFN_SERVE_SCRIPT" -- "${FFN_SERVE_ARGS[@]}"
# 另一终端
bash scripts/afd_prof_run.sh attn "$PROFILE_RUN" --serve-script "$ATTENTION_SERVE_SCRIPT" -- "${ATTENTION_SERVE_ARGS[@]}"
```
只有设备/停服等授权已满足才从预览进入实际启动。脚本路径、参数数组和环境来自[场景配置](../../../docs/scenario-contract.md)；wrapper 要求显式 `--serve-script`，没有模型或启动脚本回退。先核对所选 runner 确实接入相应角色的 profiler。
`prof_env_attn.sh` / `prof_env_ffn.sh` 也可独立 source；必须在实际启动角色的 shell 中执行。默认 skip=5/warmup=1/active=10 是示例，启动 warmup/Graph capture 可能耗尽窗口，必须以 trace 确认采到目标负载。

原生 vLLM 在实际启动命令中加 `--profiler-config`，再对对应服务 POST `/start_profile` → 发负载 → POST `/stop_profile`；完整命令见指南。它不自动控制独立 AFD FFN。没有 profiler-config 的404先查配置；不使用已弃用的目录环境变量冒充原生配置。

采集停止并确认 flush 后，在匹配 torch_npu 的容器解析：
```bash
python3 scripts/parse_profiles.py "$AFD_PROF_ROOT/$PROFILE_RUN" --layout run \
  --expected-traces-per-side "$EXPECTED_TRACES_PER_SIDE" \
  --require ASCEND_PROFILER_OUTPUT/trace_view.json \
  --require ASCEND_PROFILER_OUTPUT/kernel_details.csv \
  --summary "$RUN_DIR/evidence/profile-summary.json"
```
期望目录数量从本次拓扑和每rank实际输出数确定，不预设卡数；两侧数量不同就分别以 `--sides` 检查。自定义目录/文件名用 `--trace-dir-pattern` / `--require`。`--check-only` 不导入torch_npu，也不生成解析产物。
缺目录/缺侧/数量不符/解析后仍无非空产物均为失败；summary不覆盖旧文件。目录数量不证明rank唯一性，核对元信息和A/F PID/设备/rank。
将采集命令、版本/环境、输出路径、授权、请求成功/失败及实际窗口保存到 `evidence/profiling-plan.md`；保留原始trace/CSV，不凭固定stream ID猜配对。只有产物但没有目标负载证据，不算稳态采集通过。

## 分析标准
分析已有产物时，读 [分析步骤与 AFD 判据](references/analysis.md)，无需先跑采集。按实际 step/层切窗，每 rank 独立汇总；工具只依赖 Python 标准库：
```bash
python3 scripts/summarize_profile.py "$KERNEL_CSV" \
  --window "$START_US" "$END_US" --output "$RUN_DIR/evidence/kernel-report"
# 两组都用各自已核对的窗口，比较 candidate / baseline - 1
python3 scripts/summarize_profile.py "$CANDIDATE_CSV" \
  --window "$CANDIDATE_START_US" "$CANDIDATE_END_US" \
  --baseline "$BASELINE_CSV" --baseline-window "$BASELINE_START_US" "$BASELINE_END_US" \
  --output "$RUN_DIR/evidence/kernel-comparison"
```
输出含按 shape/dtype/core 分组的 count/p50/p90、原始行号/hash、多流区间并集和缺失组；不覆盖旧输出。窗口、列兼容和字段口径见[指南](../../../docs/profiling.md#离线汇总与两组对照)。
按场景的实际通信路径，在同一逻辑 step/层和各自 stream 配对请求/返回事件；使用 A2e/E2a 时核对其源码语义，其他路径不套用这些名称。stream 编号动态发现。核对 count/窗口/单位，保留原始 CSV，缺失不能补零。
区分：A 侧 send/等待、F 侧接收/计算/返回；等待 op 可能含远端计算、搬运和同步，不能仅靠名字拆开。
跨 rank/设备没有可靠时间对齐，就不能直接声称 shared/routed 重叠或某侧决定关键路径。累计 kernel 时长不是墙钟周期，两侧相减也不是周期变化。
有效载荷字节不等于 DMA 总字节；“无独立 dequant kernel”不等于没有转换成本。顺序对比百分比的乘法恒等式不能证明优化独立。
以 trace/shape/依赖边明确区分 observed、hypothesis、unknown；提出一个最小可证伪实验，再决定优化。不能拿 profiler-on tokens/s 更新 P6 正式基线。

## 验收、失败与输出
P7 保存 trace/CSV 和 `analysis.md`，包含现象、版本/窗口、关键证据、候选根因、未知项与下一步；证据不足时明确不归因。生成统计骨架不等于完成分析，需补上原始证据支持的判断。
`checks.trace_available/analysis_completed` 只在真实数据和分析文件齐全时通过。已有 trace 可独立分析；没有同配置 P6 时，只给 trace 层结论，不输出端到端收益归因。
已有采集封装、离线解析与 kernel 汇总对照；跨设备对齐和自动根因判断仍由实际证据决定。结束后按本次拥有的服务清理，恢复 profiler-off 配置前核对授权，不触碰他人进程。
[能力清单](../../../docs/agent-capabilities.md)、[场景契约](../../../docs/scenario-contract.md)。
