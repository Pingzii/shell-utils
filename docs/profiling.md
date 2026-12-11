# Profiling 采集与离线解析

有两条采集路径：**AFD runner 的环境变量 schedule**，以及**原生 vLLM 的启动配置 + HTTP 控制**。它们共享 torch-npu 的离线解析方法，但启动/停止方式不同；同一 worker 不同时开启两套 torch profiler。
以下命令需要目标环境已有资源/进程操作授权。本地测试只验证脚本逻辑，不代表 NPU 采集成功。

## AFD：双角色按 step 采集

采集实现来自 afd-plugin 的 `compat/npu/profiler.py`，在 runner 初始化时读取环境。新增脚本复用它，不重新实现 profiler：

| 脚本 | 用法 |
| --- | --- |
| `scripts/prof_env_attn.sh` | source 后只配置 Attention profiler 环境，不创建目录 |
| `scripts/prof_env_ffn.sh` | source 后只配置 FFN profiler 环境，不创建目录 |
| `scripts/prof_env.sh` | 两侧共享实现，不直接执行 |
| `scripts/afd_prof_run.sh` | 显式选择场景启动脚本，启动一个角色；`--print` 不建目录、不启动进程 |
| `scripts/parse_profiles.py` | 查找、解析、核对产物/数量，延迟导入 torch_npu |
| `scripts/summarize_profile.py` | 离线汇总逐 rank kernel CSV，按窗口/shape 比较，保留来源行号和 hash |

两个终端均先进入完整 shell-utils 仓库根目录，使用**相同的 RUN_NAME 和绝对 AFD_PROF_ROOT**。先启动 FFN，确认没有立即失败后再启动 Attention；不要等 F 建组完成才启 A。

```bash
# 两个终端都设置；名字要共同确定，不要各自生成不同时间戳。
export AFD_PROF_ROOT=/home/my_afd/tmp/prof
RUN_NAME=gateA_bf16_graph_run1

# 终端 F：先预览，确认设备/服务配置和授权，再运行
bash scripts/afd_prof_run.sh ffn "$RUN_NAME" --serve-script "$FFN_SERVE_SCRIPT" --print
bash scripts/afd_prof_run.sh ffn "$RUN_NAME" --serve-script "$FFN_SERVE_SCRIPT" -- "${FFN_SERVE_ARGS[@]}"

# 终端 A：使用同名 run，设备仍由现有 A/F 启动配置决定
bash scripts/afd_prof_run.sh attn "$RUN_NAME" --serve-script "$ATTENTION_SERVE_SCRIPT" --print
bash scripts/afd_prof_run.sh attn "$RUN_NAME" --serve-script "$ATTENTION_SERVE_SCRIPT" -- "${ATTENTION_SERVE_ARGS[@]}"
```

启动脚本、参数数组和环境由[场景配置](scenario-contract.md)提供。`--serve-script` 必填，wrapper 不预选模型或启动器，不改变 gate、quant、DBO 或图模式；这些值仍须两端按已验收配置设置。

```bash
bash scripts/afd_prof_run.sh attn "$RUN_NAME" \
  --serve-script /absolute/path/to/validated_serve_A.sh -- --enforce-eager
```

`--` 后参数原样传给所选启动脚本，必须由该脚本真正支持。先读取其真实接口，不假设任意 vLLM 参数都可以追加。
也可保留自己的启动流程：

```bash
source scripts/prof_env_attn.sh "$RUN_NAME"
bash "$ATTENTION_SERVE_SCRIPT" "${ATTENTION_SERVE_ARGS[@]}"
```

必须在真正启动角色的 shell 中 source；对已运行的服务再 export 不会改变 worker 环境。

默认 schedule：`SKIP_FIRST=5 WAIT=0 WARMUP=1 ACTIVE=10 REPEAT=1`，可通过 `PROF_SKIP_FIRST/PROF_WAIT/PROF_WARMUP/PROF_ACTIVE/PROF_REPEAT` 覆盖。ACTIVE/REPEAT 为正整数，其余非负。默认输出在仓库 `runs/profiling/<run>/{attn,ffn}`；可用 AFD_PROF_ROOT（兼容 PROF_ROOT）改根目录。
真实启动只接受新的角色目录，拒绝混入同名已有采集；`--print` 不产生文件。保持正常退出以触发该版本 shutdown/stop flush，具体信号处理需核对服务；只停止本次拥有的进程。

**schedule 数的是 runner 的 step，不是请求数。** 启动 warmup/profile/capture 可能消耗采集窗口；5/10 不是通用最佳值。API Ready 后发请求，并检查 trace 时间、step 和 kernel，确认捕获的是目标 prefill/decode，而不是仅初始化。
A/F 各自计数，使用相同数字不代表跨设备窗口已对齐。

## 原生 vLLM：启动参数 + HTTP 窗口

按 [vLLM-Ascend 官方 Service Profiling Guide](https://docs.vllm.ai/projects/ascend/en/latest/developer_guide/performance_and_debug/service_profiling_guide.html#1-preparation-for-collection)，在**原生 vLLM 的实际启动命令**中增加：

```bash
vllm serve "$MODEL_PATH" --port 18000 \
  --profiler-config '{"profiler":"torch","torch_profiler_dir":"/absolute/path/to/vllm_profile","torch_profiler_with_stack":false}'
# 其余模型/并行/图模式参数仍按该部署的已验证启动配置保留。
```

服务就绪后，先稳定负载，再明确启动/停止窗口（端点在根路径，不是 /v1）：

```bash
curl --fail --show-error --max-time 60 -X POST http://127.0.0.1:18000/start_profile
# 运行本次指定的短请求负载，保留其命令/日志
curl --fail --show-error --max-time 60 -X POST http://127.0.0.1:18000/stop_profile
```

没有 profiler-config 时这些路由可能不存在；404 应先查启动参数和实际版本，而不是改成 /v1/start_profile。鉴权服务使用既有安全凭据方式，不能把 key 写进日志。
此流程控制对应 API server 管理的 workers，**不能假定会自动覆盖另一个 AFD FFN 服务**。PD 场景需按官方说明分别控制 P/D 服务，不能默认代理广播。
目标 vLLM 版本必须支持该字段；文档 latest 的 per-session kwargs 不能盲目用于旧 pin。AFD 固定启动器没有任意透传参数，若要用它承载原生 profiler，须先明确控制接口和 FFN 覆盖，再单独适配。

## 离线 analyse 与完整性检查

在装有匹配 torch_npu 的容器内执行。解析会在每个 raw trace 目录生成/补充派生结果，不删除 raw；已满足要求的目录跳过。

```bash
# 多个 run，每个含 attn/ffn；数量按实际拓扑和每rank输出数设置
python3 scripts/parse_profiles.py "$AFD_PROF_ROOT" \
  --expected-traces-per-side "$EXPECTED_TRACES_PER_SIDE" --summary "$RUN_DIR/evidence/profile-summary.json"

# 只检查一个 run，要求 timeline 和 kernel 表同时存在且非空；不导入 torch_npu
python3 scripts/parse_profiles.py "$AFD_PROF_ROOT/$RUN_NAME" --layout run \
  --check-only --expected-traces-per-side "$EXPECTED_TRACES_PER_SIDE" \
  --require ASCEND_PROFILER_OUTPUT/trace_view.json \
  --require ASCEND_PROFILER_OUTPUT/kernel_details.csv

# 原生 vLLM 的平铺输出，直接搜索 trace 目录
python3 scripts/parse_profiles.py /absolute/path/to/vllm_profile --layout traces
```

默认识别 `*_ascend_pt`，默认要求非空 `ASCEND_PROFILER_OUTPUT/trace_view.json`。名称变化可用 `--trace-dir-pattern '*_ascend_pt'` 和重复 `--require RELATIVE_FILE` 指定；显式 require 替换默认列表，要两者就同时列出。
`--layout runs` 是默认的多 run 结构，`run` 是单 run 的侧目录，`traces` 为平铺/单个 raw trace 根目录。只有 A 侧时显式 `--sides attn`；不要把缺 F 当完整双端采集。
没有目录、没有 trace、缺侧、数量不符、analyse 异常、返回后产物缺失/为空均返回非零；summary 已存在时拒绝覆盖。
`analysed` 只统计产物检查通过的目录；`already_ready` 表示此前已有满足要求的非空文件。
解析进度输出到stderr，每个trace报告CHECK/ANALYSE/完成及耗时；stdout仍为最终JSON。长任务使用持久会话并保留日志，连接超时后先确认原解析进程是否仍在运行，再决定重试。

数量检查**不证明 rank 唯一性**：仍须核对目录内 profiler 元信息、PID/设备/rank 和进程映射。文件检查不验证 timeline 的语义或采样窗口；目录数量达到期望也不能单独证明各rank覆盖完整，更不能将“解析完成”当作根因已确定。

P7 保留原始trace、CSV、summary、采集配置、窗口、设备映射及分析结论。Profiler-on 数据始终独立于正式性能基线。

## 离线汇总与两组对照

`summarize_profile.py` 不需要 torch/torch_npu，不导入模型，也不启动服务。输入是**一个 rank/device 的 `kernel_details.csv`**；先按 trace 确认目标 prefill/decode/step，再传该表时间轴上的微秒范围：

```bash
python3 scripts/summarize_profile.py "$KERNEL_CSV" \
  --window "$START_US" "$END_US" --output "$RUN_DIR/evidence/attn-rank0"

# 仅当该CSV确实带Step Id时使用；不会从其他rank推断
python3 scripts/summarize_profile.py "$KERNEL_CSV" \
  --step "$STEP_ID" --output "$RUN_DIR/evidence/attn-step"

python3 scripts/summarize_profile.py "$CANDIDATE_CSV" \
  --window "$CANDIDATE_START_US" "$CANDIDATE_END_US" \
  --baseline "$BASELINE_CSV" --baseline-window "$BASELINE_START_US" "$BASELINE_END_US" \
  --output "$RUN_DIR/evidence/attn-rank0-comparison"
```

`--output` 必须是新目录，生成 `summary.json` 与 `analysis.md`；输入原文件不变。对 A/F 各 rank 分别执行，不能将未对齐的多个设备 CSV 拼成一个表。
`--step` 与 `--window` 互斥；对照侧可分别用 `--baseline-step` 或 `--baseline-window`，显式选窗时两组都要选择范围。Step模式仅包含对应标记的kernel，未标记工作排除在coverage之外。F侧没有该列时使用有本地trace边界证据的时间窗，缺字段不会自动退回整表或借用A侧编号。
未指定窗口时覆盖第一条 kernel 开始到最后一条结束，适合先盘点；**不自动代表纯 decode 或一个完整 forward**。窗口化对照要求两组分别指定窗口，因为绝对时间戳不同。两组均不选窗也可比较全表，但必须核实负载组成。

支持 UTF-8（含 BOM）CSV，必需列为 `Name`/`Kernel Name`、`Start Time(us)`、`Duration(us)`、`Stream ID`，支持空格/大小写变体和 `start_us/duration_us/stream_id`。可选 `Type`、`Accelerator Core`/`Core Type`/`Task Type`、`Input Shapes`、`Input Data Types`、`Device ID`。不猜其他时间单位；聚合算子表、空表、无效数字和多设备混合表明确报错。

| 输出 | 口径 |
| --- | --- |
| `operators` | name/type/core/input shape/input dtype 分组；跨流同组可合并，MIX_AIC/AI_CORE 与不同 shape/dtype 保持独立 |
| count/mean/p50/p90/min/max/total | 完整落在窗口内的 kernel 实例；p90 采用相邻次序值线性插值，不是 step/层耗时 |
| `source` / `source_line_ranges` | 原 CSV 绝对路径、SHA-256、字节数、列映射；行号为1起算的物理文本行范围，支持带换行的引用字段 |
| `covered_kernel_union_us` | 各流记录区间的并集；跨边界 kernel 按窗口裁剪，仅参与 coverage、不进入完整实例分布 |
| `uncovered_us` / 最大未覆盖区间 | 选窗中没有记录 kernel 覆盖的时间；不是已证明的硬件 idle 或 CPU 下发气泡 |
| `summed_duration_share_percent` | 某组占完整 kernel 时长**之和**的比例；可能有多流重叠，不是墙钟占比 |
| `comparison` | candidate / baseline − 1；p50 正值表示单实例更慢；count 也保留，缺失组及零基准的相对变化为 null，不补零 |

Markdown给出统计和待补分析项；完整组键、行号及对照在JSON。它不自动匹配step/层，不从算子名判断瓶颈，也不校准设备时钟。按[分析步骤](../.agents/skills/afd-profiling/references/analysis.md)核对时序、源代码和请求，再补完Observed / Hypothesis / Unknown / Next measurement。采集/解析失败或判读异常时查[问题库P7索引](../knowledge-base/README.md)，具体通信语义与归因判据集中在[KB-012](../knowledge-base/KB-012-profile-interpretation.md)。
工具会读入整份 kernel CSV，`--window` 不减少读取内存。优先采集短窗口；超大采集应在合适内存的主机处理。它不读入巨大的 timeline JSON。

本次方法参考 awesome-mindie-skills 中实际链接的采集与分析 skill，固定版本及采用范围见[借鉴来源](../.agents/skills/afd-profiling/references/analysis.md#借鉴来源)。
