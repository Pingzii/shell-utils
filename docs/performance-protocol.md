# 流式性能比较协议

此协议用于“相同负载、相同客户端并发下，不同部署何时占优”的实验。参数在所选场景中定义，skill只描述执行和验收；故障记录进入[问题库](../knowledge-base/README.md)。

## 单一事实源与前置

本轮V4场景从[性能配置模板](../scenarios/deepseek-v4-flash-perf.example.json)复制成私有文件。填写实际模型目录、容器、框架/算子/AISBench版本；模型目录和served model name只有这一份来源，启动和评测都从它读取。其他模型选择自己的场景，不修改通用skill。
精度与性能的输出预算分开：本模板的GSM8K为2048，性能为每题1024；精度两组对照使用相同预算。V4.1权重及其平台条件不属于本轮V4场景。
复核设备预约、端口、已有服务归属、源码/补丁与精度证据。仅有示例配置不能证明运行时支持；开始长负载前先做当前部署的正确性和真实长度冒烟。

## 评测API与参数映射

| 模式 | 实际模型配置/注册名 | 流式 | EOS |
| --- | --- | --- | --- |
| accuracy | `vllm_api_general_chat.py` / `vllm_api_general_chat` | False | 正常停止 |
| perf | `vllm_api_stream_chat.py` / `vllm_api_stream_chat` | True | 固定长度实验使用ignore_eos=True，并验证实际输出 |

脚本按mode选择两份独立配置，保留各自的模型类型和导入，不把同一文件反复切换。若现场使用`vllm_stream_chat.py`等别名，先核对CLI注册名实际解析的文件；缺少所选配置会报错，不能静默回退general-chat。
通过当前Python安装位置定位AISBench，禁止复制旧机器的site-packages路径。CLI以当前安装版本为准，统一入口使用其已验证的模型/数据集调用：

```bash
bash scripts/aisbench_run.sh perf --host "$API_HOST" --port "$API_PORT" \
  --model "$SERVED_MODEL_NAME" --model-path "$MODEL_PATH" \
  --input-len 8192 --output-len 1024 --concurrency 32 --request-count 128
```

| 参数 | 配置落点 / 语义 |
| --- | --- |
| `--input-len` | synthetic_config的Input MinValue=MaxValue；名义长度，不等于实测InputTokens |
| `--output-len` | synthetic Output MinValue=MaxValue，以及模型配置max_out_len |
| `--concurrency` | 模型配置batch_size，全局最大在途请求数，不乘DP |
| `--request-count` | synthetic_config.RequestCount，与成功/失败请求核对 |
| perf模式 | stream=True、request_rate=0、ignore_eos=True；不沿用出厂batch_size=1/max_out_len=512 |
| `--context-limit` | API未返回max_model_len时使用已核实的服务限制；不能提高API已声明的上限 |

本wrapper不提供`--num-prompts`。这里用RequestCount控制synthetic样本量；不能把其他AISBench版本的CLI开关直接搬进来，也不宣称该开关在所有版本永远无效。
accuracy仍使用general-chat，实际精度预算来自本场景和生效配置；独立评测可继续使用`--max-out-len`。

## 有效性检查

- **真实流式。** 对当前服务运行[check_stream.py](../scripts/check_stream.py)，要求text/event-stream及多个实际content/reasoning chunk，并保存时间戳。正的ttft/tpot、配置文件名、退出0都不是单独的证明；chunk数也不是token数。
- **缓存。** 本轮synthetic无缓存对照，两端/混部均设PREFIX_CACHING=0，实际命令含`--no-enable-prefix-caching`。缓存可能污染重复输入的比较，但不能据此未经检查就宣布所有历史结果虚高。研究缓存收益时另建明确场景。
- **长度。** 名义ISL+OSL必须小于服务context，给模板/特殊token留空间；实测最大InputTokens+OutputTokens必须不超context。不能把模板开销写死为固定token数。本模板的12288/20480/139264是候选预算，仍须检查checkpoint支持与实际容量。
- **输出。** ignore_eos=True只是请求策略，仍核对OutputTokens的min/max达到目标OSL。提前结束、被服务端截断或失败的点不能冒充固定长度结果。
- **服务身份。** 核对API监听PID/祖先进程、starttime、命令指纹和当前日志。每点保存对应POST窗口，并检查数量；有重试/热身时单列，不能只靠总条数证明身份。端口占用不杀未知进程。
- **指标。** 原生CSV的无单位数值必须按被测版本确认是秒还是毫秒，并与打印报告抽样核对。`read_aisbench_perf.py`要求声明单位；有显式单位则按显式值转换，记录source hash。

一些AISBench版本会让非流式时延指标退化，另一些会置零/移除，具体查被测源码。非流式吞吐和E2EL本身不因此作废，但其TTFT/TPOT不能作为真实token到达时延。本轮需要TPOT，因此perf统一使用stream配置。

## 拓扑与等资源基线

场景中的`deployments`是拓扑表的唯一来源。当前V4场景固定TP1及256专家的均匀EP协议：A>=F、A%F=0、专家数%F=0；各角色设备数与DP×TP匹配，A/F设备不重叠。
混部为单个完整模型服务，非单OS进程；不使用AFD role/connector。混部EP规模须整除本场景专家数，因此本轮不包含六卡混部。此限制不能推广为所有模型/带padding或uneven-EP实现永久不支持六卡。

| 本轮比较 | 等总卡数基线 |
| --- | --- |
| 2A2F | 4卡混部 |
| 6A2F、4A4F | 同一组8卡混部 |
| 4A2F | 无当前协议下的六卡混部；只报告自身曲线与资源效率 |

`check_topology.py`做所选协议的本地检查，不导入NPU。单角色启动检查不能证明对端实际配置一致，仍须双端验收。

## 单点任务怎么配置

`perf_matrix.py run`只按命令参数选择部署/负载，随后遍历profile中的所有`batch_sizes`和`repetitions`。用户只要求一个点时，从已填实际身份的完整profile复制新文件，再筛选这三个集合；不要直接拿全矩阵profile启动run，也不要给CLI添加不存在的`--batch-size`参数。

以本页链接的场景为例：

| 用户任务 | deployments仅保留 | workloads仅保留 | batch_sizes |
| --- | --- | --- | --- |
| AFD 4A2F、16K/1K、BS128 | `afd-4a2f` | `16k_1k` | `[128]` |
| AFD 4A2F、128K/1K、BS512 | `afd-4a2f` | `128k_1k` | `[512]` |
| 8卡混部、128K/1K、BS512 | `mix-8` | `128k_1k` | `[512]` |

设备、context和其他服务参数继续取被选中的profile条目；复核是否适合现场，不从聊天里额外抄一份默认值。`request_multiplier=4`时上述两档分别为每轮512/2048请求；这是本模板的采样策略，不是BS的定义。`repetitions=3`时单点计划应恰好3条，命令预览必须显示对应设备、rank及context。
原生混部和AFD都用stream_chat及同一synthetic长度/并发定义。切换部署时只将API目标与当前服务对应，版本、模型、图策略、缓存和采样口径保持本次对照约定；6卡AFD对8卡混部不能报告为等卡数收益。

## 从计划到执行

```bash
# 只读本地计划；示例为90个参数点×3次=270个正式run，不会访问设备
python3 scripts/perf_matrix.py plan --profile "$PROFILE"

# 先预览由同一profile生成的环境与命令
python3 scripts/perf_matrix.py serve --profile "$PROFILE" \
  --deployment afd-2a2f --workload 8k_1k --role ffn --print

# 获得本轮资源使用授权、确认参数后，F先启动，A在另一持久终端加入
python3 scripts/perf_matrix.py serve --profile "$PROFILE" \
  --deployment afd-2a2f --workload 8k_1k --role ffn
python3 scripts/perf_matrix.py serve --profile "$PROFILE" \
  --deployment afd-2a2f --workload 8k_1k --role attention

# 普通混部选择单服务role=mix，启用Ascend原生插件集合，不加载afd
python3 scripts/perf_matrix.py serve --profile "$PROFILE" \
  --deployment mix-4 --workload 8k_1k --role mix --print
```

服务就绪后做真实请求、核对精度复用依据并完成预先规定的热身。`serve`只执行一个前台角色，不实现设备预约、后台daemon或自动清理。切换部署前按归属温和停止自己的全部角色，确认HBM/端口释放。
将当前启动器PID的身份写入服务证据，可用以下命令取得不含完整argv/环境的指纹：

```bash
python3 scripts/perf_matrix.py identity --pid "$API_LAUNCH_PID"
python3 scripts/check_stream.py --host "$API_HOST" --port "$API_PORT" \
  --model "$SERVED_MODEL_NAME" --output "$STREAM_EVIDENCE"
```

服务证据JSON示例（替换所有占位值，不将示例标为实测）：

```json
{
  "deployment": "afd-2a2f", "workload": "8k_1k",
  "host": "127.0.0.1", "port": 18000, "model": "DeepSeek-V4-Flash",
  "accuracy_accepted": true, "accuracy_evidence": "actual-P5-result-and-version-reference",
  "warmup_complete": true, "warmup_evidence": "actual-warmup-log",
  "aisbench_units_verified": true, "numeric_csv_latency_unit": "s",
  "api_log": "/absolute/path/to/current-api.log",
  "kv_tokens_per_replica": null,
  "processes": [
    {"role": "attention", "pid": 12345, "start_ticks": "actual", "cmdline_sha256": "actual"},
    {"role": "ffn", "pid": 12346, "start_ticks": "actual", "cmdline_sha256": "actual"}
  ]
}
```

混部使用单个role=mix；PID必须是当前API监听进程或其启动祖先，不是同名随机进程。按当前版本确认CSV单位，模板里的`s`不自动成为设备事实。工具核对进程/端口和日志，精度/热身证据仍由Agent核验，布尔值不替代原始证据。

`VLLM_PLUGINS`按entry-point名称选择平台和通用插件，不是只选硬件平台。混部启动器显式包含`ascend,ascend_model,ascend_kv_connector,ascend_service_profiling`，身份检查要求平台与模型注册均存在、仅允许Ascend原生entry points且不含`afd`。不能改回单独`ascend`；症状与版本依据见[KB-024](../knowledge-base/KB-024-native-model-plugin.md)。

`kv_tokens_per_replica`未知时用`null`；已知时必须是**每个独立KV副本一个正整数**的非空JSON列表。TP1混部DP8对应8项，4A4F的Attention DP4对应4项，不能填合计或单个标量。该字段在请求前校验，详见[KB-025](../knowledge-base/KB-025-kv-capacity-evidence.md)。

```bash
# 仅扫描已经启动、属于本轮的一个部署/负载；不自动SSH、构建、占卡或停模型
python3 scripts/perf_matrix.py run --profile "$PROFILE" \
  --deployment afd-2a2f --workload 8k_1k \
  --service-evidence "$SERVICE_EVIDENCE" --root "$EXPERIMENT_ROOT"

# 中断后同配置续跑；已通过点跳过，失败重试进入新attempt
python3 scripts/perf_matrix.py run --profile "$PROFILE" \
  --deployment afd-2a2f --workload 8k_1k \
  --service-evidence "$SERVICE_EVIDENCE" --root "$EXPERIMENT_ROOT" --resume

# 可选：只执行某个repeat，便于在更换部署后按A/B、B/A顺序交错
python3 scripts/perf_matrix.py run --profile "$PROFILE" \
  --deployment afd-2a2f --workload 8k_1k --repeat 2 \
  --service-evidence "$SERVICE_EVIDENCE" --root "$EXPERIMENT_ROOT" --resume

python3 scripts/perf_matrix.py summary --root "$EXPERIMENT_ROOT" --output "$NEW_REPORT_DIR"
```

每次只处理已确认的部署和负载；默认run完成该部署/负载所有repeat。需要交错部署顺序时用`--repeat`分批执行，切换前温和停止自己的旧服务并重新核对身份/热身；`--resume`只跳过已经通过的点。每点请求数=C×request_multiplier，本模板为4C，不把请求数当并发。
新profile或源码/服务实质改变使用新实验root。脚本在本机容器内使用`/proc`和`ss`核对身份；不同命名空间/远端客户端不能靠伪造PID通过。
run会先检查`ss -ltnpH`能否执行，再核对服务监听归属；依赖缺失/损坏不能解释为服务必然不健康。按已有授权安装必要包并复验，处理方式见[KB-023](../knowledge-base/KB-023-missing-ss.md)。
解析器只支持已说明的原生CSV/common JSON成对格式，缺列、阶段不符或多份报告时停止并保留原件，不抓日志中的第一个数字。无法识别的新版本先补适配再继续。

## KV容量与排队

从启动日志确认各独立Attention/混部DP副本的KV token容量。TP切片或PP阶段不能当作独立副本相加；本轮TP1时才可按副本分别估算：

```text
单副本完整长序列容量 ≈ floor(KV池token数 / (实际ISL + OSL))
总可驻留序列估计 ≈ 各独立DP副本容量之和
```

这是忽略碎片、异构池和调度的估算，不是准入保证。记录running/waiting、抢占与负载分布，缺日志则容量UNKNOWN。目标并发超过估计值标QUEUED_ESTIMATE；该点仍可用于用户侧吞吐/TPOT比较，但不能解释为相同物理decode batch或纯kernel成本。OOM、超时与失败保留状态，不填零吞吐。

## 产物与比较

`summary.csv`导出各轮已解析的TTFT/TPOT/E2EL mean/p50/p90、请求计数和输入/输出长度范围；缺失分位数保持空值，不用其他轮次补齐。跨轮聚合时说明是“每轮mean的中位数”还是“每轮p50的中位数”，两者均不等于合并所有请求后重新计算的分位数。完整蓝区交接包仍按[正式任务](afd-vs-mixed-performance-task.md)补配置身份、时间和失败历史，不将summary称作全字段自动导出器。

```text
EXPERIMENT_ROOT/profile.json
EXPERIMENT_ROOT/DEPLOYMENT/ISL_OSL/stream-probe-*.json
EXPERIMENT_ROOT/DEPLOYMENT/ISL_OSL/bBATCH/rREPEAT/attempt-0001/
  case.json                 状态、版本、服务证据、容量标记与原生指标来源
  benchmark.log             该点客户端日志
  server-posts.log          本轮API日志的POST片段
  hbm.txt                   该点npu-smi快照或明确的不可用记录
  aisbench/                 原生报告和service_info、synthetic、model配置快照
```

配置锁防止本工具并行改同一AISBench；原文件在包目录保存受限权限的`.before-sweep`备份。结束时仅恢复仍与本工具已核对指纹一致的文件；出现外部改动则保留原备份并报错，不覆盖他人修改。模型配置的归档副本隐藏字面API凭据，同时记录实际源文件hash。
直接调用`aisbench_run.sh`则保留修改后的共享配置及`.bak.*`备份，没有矩阵执行器的自动恢复；两种调用方式的归档仍记录实际生效值。
`summary.csv`逐点包含部署/卡数、ISL/OSL、batch、请求数、repeat、status、total/output token/s、TPOT mean/p50/p90、TTFT、实际长度、容量标记、错误与证据路径；未运行和失败不补零。原始attempt全部保留，汇总采用每个repeat的最新attempt。
`comparison.json`只配对相同负载、相同并发、相同卡数的AFD/混部，计算中位output吞吐提升和TPOT降低，并保留两侧重复数；重复不足标preliminary，无等卡基线则明确标记。本次[正式性能任务](afd-vs-mixed-performance-task.md)由绿区回传逐轮表、逐点表和实际配置，蓝区据此分别画吞吐与TPOT曲线并分析优势区间。现有summary字段不足完整交接时，从case/profile及原生结果补齐，不能只给绿区路径；具体列名、行数和分批复制方式按任务中的回传协议执行。

## 参考与验收边界

配置类型及报告结构参考[AISBench stream配置](https://github.com/AISBench/benchmark/blob/master/ais_bench/benchmark/configs/models/vllm_api/vllm_api_stream_chat.py)、[默认汇总器](https://github.com/AISBench/benchmark/blob/master/ais_bench/benchmark/summarizers/default_perf.py)和[指标计算器](https://github.com/AISBench/benchmark/blob/master/ais_bench/benchmark/calculators/base_perf_metric_calculator.py)。链接不是被测版本pin，必须记录现场版本并核对单位、算法与字段。
本地模拟测试只能验证分流、SSE观察、解析和配置/索引行为。正式验收仍需要目标设备实跑：有效流式证据、正确服务、完整请求、实际长度、匹配版本与原始报告。
